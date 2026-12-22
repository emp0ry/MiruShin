#pragma once

#include <chrono>
#include <cstdint>
#include <functional>
#include <memory>
#include <optional>
#include <string>
#include <utility>
#include <vector>

namespace discordpp {
class Client;
}

namespace mirushin {

struct DiscordActivity {
  int type = 3;
  std::string name, details, details_url, state, state_url;
  std::string large_image, large_text, large_url;
  std::string small_image, small_text, small_url;
  int64_t start = 0, end = 0;
  std::vector<std::pair<std::string, std::string>> buttons;
};

struct DiscordTokens {
  std::string access, refresh;
  int32_t expires_in = 0;
};

enum class DiscordFailure { kNone, kCancelled, kRejected, kUnavailable };

/// One Discord client for the process. Call every method on the main thread,
/// where Pump() also delivers the callbacks.
class DiscordPresence {
 public:
  using TokensCallback = std::function<void(DiscordFailure, DiscordTokens)>;

  explicit DiscordPresence(uint64_t application_id);
  ~DiscordPresence();

  void SignIn(TokensCallback done);
  void Refresh(const std::string& refresh_token, TokensCallback done);

  /// Without a token the SDK talks to the Discord app on the same device.
  void Show(const std::optional<std::string>& access_token,
            DiscordActivity activity);
  void Clear();

  /// Runs pending SDK callbacks. Returns false when nothing is left to do.
  bool Pump();

  std::function<void(std::string)> on_user;
  std::function<void()> on_rejected;

 private:
  void Send();
  void Drop();
  void Linger();

  const uint64_t application_id_;
  std::shared_ptr<discordpp::Client> client_;
  std::optional<DiscordActivity> activity_;
  std::string token_;
  bool ready_ = false;
  int requests_ = 0;
  uint64_t sign_in_ = 0;
  TokensCallback signing_in_;
  std::chrono::steady_clock::time_point linger_until_;
};

}  // namespace mirushin
