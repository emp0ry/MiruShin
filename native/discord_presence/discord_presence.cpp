#include "discord_presence.h"

#define DISCORDPP_IMPLEMENTATION
#if __has_include(<discord_partner_sdk/discordpp.h>)
#include <discord_partner_sdk/discordpp.h>
#else
#include "discordpp.h"
#endif

namespace mirushin {
namespace {

// Discord closes the socket with this code when it refuses the token.
constexpr int32_t kAuthenticationFailed = 4004;

std::optional<std::string> Optional(const std::string& value) {
  if (value.empty()) return std::nullopt;
  return value;
}

DiscordFailure Failure(const discordpp::ClientResult& result) {
  if (result.Successful()) return DiscordFailure::kNone;
  if (result.Type() == discordpp::ErrorType::Aborted) {
    return DiscordFailure::kCancelled;
  }
  const auto status = static_cast<int>(result.Status());
  if (result.Type() == discordpp::ErrorType::HTTPError &&
      (status == 400 || status == 401)) {
    return DiscordFailure::kRejected;
  }
  return DiscordFailure::kUnavailable;
}

discordpp::Activity Convert(const DiscordActivity& source) {
  discordpp::Activity activity;
  activity.SetType(static_cast<discordpp::ActivityTypes>(source.type));
  activity.SetName(source.name);
  activity.SetDetails(Optional(source.details));
  activity.SetDetailsUrl(Optional(source.details_url));
  activity.SetState(Optional(source.state));
  activity.SetStateUrl(Optional(source.state_url));

  discordpp::ActivityAssets assets;
  assets.SetLargeImage(Optional(source.large_image));
  assets.SetLargeText(Optional(source.large_text));
  assets.SetLargeUrl(Optional(source.large_url));
  assets.SetSmallImage(Optional(source.small_image));
  assets.SetSmallText(Optional(source.small_text));
  assets.SetSmallUrl(Optional(source.small_url));
  activity.SetAssets(assets);

  if (source.start > 0) {
    discordpp::ActivityTimestamps timestamps;
    timestamps.SetStart(static_cast<uint64_t>(source.start));
    if (source.end > 0) timestamps.SetEnd(static_cast<uint64_t>(source.end));
    activity.SetTimestamps(timestamps);
  }
  for (const auto& [label, url] : source.buttons) {
    discordpp::ActivityButton button;
    button.SetLabel(label);
    button.SetUrl(url);
    activity.AddButton(button);
  }
  return activity;
}

}  // namespace

DiscordPresence::DiscordPresence(uint64_t application_id)
    : application_id_(application_id),
      client_(std::make_shared<discordpp::Client>()) {
  client_->SetApplicationId(application_id_);
  client_->SetStatusChangedCallback([this](discordpp::Client::Status status,
                                           discordpp::Client::Error error,
                                           int32_t detail) {
    ready_ = status == discordpp::Client::Status::Ready;
    if (ready_) {
      if (const auto user = client_->GetCurrentUserV2(); user && on_user) {
        on_user(user->DisplayName());
      }
      Send();
    } else if (status == discordpp::Client::Status::Disconnected) {
      token_.clear();
      if (error == discordpp::Client::Error::UnexpectedClose &&
          detail == kAuthenticationFailed) {
        activity_.reset();
        if (on_rejected) on_rejected();
      }
    }
  });
}

DiscordPresence::~DiscordPresence() = default;

void DiscordPresence::SignIn(TokensCallback done) {
  // The user can leave the Discord page and start again.
  if (signing_in_) {
    client_->AbortAuthorize();
    auto abandoned = std::move(signing_in_);
    signing_in_ = nullptr;
    abandoned(DiscordFailure::kCancelled, {});
  }
  const uint64_t attempt = ++sign_in_;
  signing_in_ = std::move(done);

  const auto finish = [this, attempt](DiscordFailure failure,
                                      DiscordTokens tokens) {
    if (attempt != sign_in_ || !signing_in_) return;
    auto callback = std::move(signing_in_);
    signing_in_ = nullptr;
    Linger();
    callback(failure, std::move(tokens));
  };

  const auto verifier = client_->CreateAuthorizationCodeVerifier();
  discordpp::AuthorizationArgs args;
  args.SetClientId(application_id_);
  args.SetScopes(discordpp::Client::GetDefaultPresenceScopes());
  args.SetCodeChallenge(verifier.Challenge());
  client_->Authorize(args, [this, attempt, finish,
                            secret = std::string(verifier.Verifier())](
                               discordpp::ClientResult result, auto code,
                               auto redirect_uri) {
    if (attempt != sign_in_) return;
    if (!result.Successful()) {
#if defined(__APPLE__)
      // On iOS, cancelling the system sheet in SDK 1.11.25943 returns
      // AuthorizationFailed with no code. Terminate this attempt without
      // exchanging anything or changing the previously connected account.
      if (code.empty() && result.Type() == discordpp::ErrorType::AuthorizationFailed &&
          result.Error() == "invalid state") {
        finish(DiscordFailure::kCancelled, {});
        return;
      }
#endif
      finish(Failure(result), {});
      return;
    }
    client_->GetToken(
        application_id_, code, secret, redirect_uri,
        [finish](discordpp::ClientResult result, auto access, auto refresh,
                 discordpp::AuthorizationTokenType, int32_t expires_in, auto) {
          finish(Failure(result),
                 {std::string(access), std::string(refresh), expires_in});
        });
  });
}

void DiscordPresence::Refresh(const std::string& refresh_token,
                              TokensCallback done) {
  ++requests_;
  client_->RefreshToken(
      application_id_, refresh_token,
      [this, done](discordpp::ClientResult result, auto access, auto refresh,
                   discordpp::AuthorizationTokenType, int32_t expires_in,
                   auto) {
        --requests_;
        Linger();
        done(Failure(result),
             {std::string(access), std::string(refresh), expires_in});
      });
}

void DiscordPresence::Show(const std::optional<std::string>& access_token,
                           DiscordActivity activity) {
  activity_ = std::move(activity);
  if (!access_token) {
    Drop();
    Send();
    return;
  }
  if (*access_token == token_) {
    if (ready_) Send();
    return;
  }
  token_ = *access_token;
  client_->UpdateToken(
      discordpp::AuthorizationTokenType::Bearer, token_,
      [this, token = token_](discordpp::ClientResult result) {
        if (token != token_) return;
        if (!result.Successful()) {
          token_.clear();
        } else if (ready_) {
          Send();
        } else {
          client_->Connect();
        }
      });
}

void DiscordPresence::Send() {
  if (!activity_) return;
  client_->UpdateRichPresence(Convert(*activity_),
                              [](discordpp::ClientResult) {});
}

void DiscordPresence::Drop() {
  if (token_.empty()) return;
  token_.clear();
  ready_ = false;
  client_->Disconnect();
}

void DiscordPresence::Clear() {
  activity_.reset();
  client_->ClearRichPresence();
  Drop();
  Linger();
}

void DiscordPresence::Linger() {
  linger_until_ = std::chrono::steady_clock::now() + std::chrono::seconds(5);
}

bool DiscordPresence::Pump() {
  discordpp::RunCallbacks();
  return activity_ || signing_in_ || requests_ > 0 ||
         std::chrono::steady_clock::now() < linger_until_;
}

}  // namespace mirushin
