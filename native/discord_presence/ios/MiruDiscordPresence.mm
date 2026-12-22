#import <Flutter/Flutter.h>

#include "discord_presence.h"

using mirushin::DiscordActivity;
using mirushin::DiscordFailure;
using mirushin::DiscordPresence;
using mirushin::DiscordTokens;

static std::string MiruString(NSDictionary *source, NSString *key) {
  id value = source[key];
  return [value isKindOfClass:NSString.class] ? std::string([value UTF8String]) : std::string();
}

static int64_t MiruInteger(NSDictionary *source, NSString *key) {
  id value = source[key];
  return [value isKindOfClass:NSNumber.class] ? [value longLongValue] : 0;
}

static NSDictionary *MiruMap(NSDictionary *source, NSString *key) {
  id value = source[key];
  return [value isKindOfClass:NSDictionary.class] ? value : @{};
}

static DiscordActivity MiruActivity(NSDictionary *source) {
  DiscordActivity activity;
  activity.type = static_cast<int>(MiruInteger(source, @"type"));
  activity.name = MiruString(source, @"name");
  activity.details = MiruString(source, @"details");
  activity.details_url = MiruString(source, @"details_url");
  activity.state = MiruString(source, @"state");
  activity.state_url = MiruString(source, @"state_url");
  NSDictionary *assets = MiruMap(source, @"assets");
  activity.large_image = MiruString(assets, @"large_image");
  activity.large_text = MiruString(assets, @"large_text");
  activity.large_url = MiruString(assets, @"large_url");
  activity.small_image = MiruString(assets, @"small_image");
  activity.small_text = MiruString(assets, @"small_text");
  activity.small_url = MiruString(assets, @"small_url");
  NSDictionary *timestamps = MiruMap(source, @"timestamps");
  activity.start = MiruInteger(timestamps, @"start");
  activity.end = MiruInteger(timestamps, @"end");
  id buttons = source[@"buttons"];
  if ([buttons isKindOfClass:NSArray.class]) {
    for (NSDictionary *button in buttons) {
      activity.buttons.emplace_back(MiruString(button, @"label"), MiruString(button, @"url"));
    }
  }
  return activity;
}

static DiscordPresence::TokensCallback MiruReply(FlutterResult result) {
  return [result](DiscordFailure failure, DiscordTokens tokens) {
    switch (failure) {
      case DiscordFailure::kNone:
        result(@{
          @"access" : @(tokens.access.c_str()),
          @"refresh" : @(tokens.refresh.c_str()),
          @"expiresIn" : @(tokens.expires_in),
        });
        break;
      case DiscordFailure::kCancelled:
        result([FlutterError errorWithCode:@"cancelled" message:nil details:nil]);
        break;
      case DiscordFailure::kRejected:
        result([FlutterError errorWithCode:@"rejected" message:nil details:nil]);
        break;
      case DiscordFailure::kUnavailable:
        result([FlutterError errorWithCode:@"unavailable" message:nil details:nil]);
        break;
    }
  };
}

// AppDelegate looks this class up by name, because builds without the Discord
// SDK do not contain it.
@interface MiruDiscordPresence : NSObject
+ (void)registerWithMessenger:(NSObject<FlutterBinaryMessenger> *)messenger;
@end

@implementation MiruDiscordPresence {
  FlutterMethodChannel *_channel;
  std::unique_ptr<DiscordPresence> _presence;
  NSTimer *_timer;
}

+ (void)registerWithMessenger:(NSObject<FlutterBinaryMessenger> *)messenger {
  static MiruDiscordPresence *shared;
  shared = [[MiruDiscordPresence alloc] initWithMessenger:messenger];
}

- (instancetype)initWithMessenger:(NSObject<FlutterBinaryMessenger> *)messenger {
  self = [super init];
  if (self) {
    _channel = [FlutterMethodChannel methodChannelWithName:@"mirushin/discord"
                                           binaryMessenger:messenger];
    __weak MiruDiscordPresence *weakSelf = self;
    [_channel setMethodCallHandler:^(FlutterMethodCall *call, FlutterResult result) {
      [weakSelf handle:call result:result];
    }];
  }
  return self;
}

- (DiscordPresence *)presence {
  if (!_presence) {
    NSString *identifier = [NSBundle.mainBundle objectForInfoDictionaryKey:@"MiruDiscordApplicationId"];
    _presence = std::make_unique<DiscordPresence>(strtoull(identifier.UTF8String, nullptr, 10));
    __weak FlutterMethodChannel *channel = _channel;
    _presence->on_user = [channel](std::string name) {
      [channel invokeMethod:@"user" arguments:@(name.c_str())];
    };
    _presence->on_rejected = [channel] { [channel invokeMethod:@"rejected" arguments:nil]; };
  }
  return _presence.get();
}

- (void)pump {
  if (_timer) return;
  __weak MiruDiscordPresence *weakSelf = self;
  _timer = [NSTimer timerWithTimeInterval:0.1
                                  repeats:YES
                                    block:^(NSTimer *timer) {
                                      MiruDiscordPresence *owner = weakSelf;
                                      if (owner && owner->_presence->Pump()) return;
                                      [timer invalidate];
                                      if (owner) owner->_timer = nil;
                                    }];
  [NSRunLoop.mainRunLoop addTimer:_timer forMode:NSRunLoopCommonModes];
}

- (void)handle:(FlutterMethodCall *)call result:(FlutterResult)result {
  if ([call.method isEqualToString:@"signIn"]) {
    self.presence->SignIn(MiruReply(result));
  } else if ([call.method isEqualToString:@"refresh"]) {
    self.presence->Refresh([call.arguments UTF8String], MiruReply(result));
  } else if ([call.method isEqualToString:@"show"]) {
    std::optional<std::string> token;
    if ([call.arguments[@"token"] isKindOfClass:NSString.class]) {
      token = MiruString(call.arguments, @"token");
    }
    self.presence->Show(token, MiruActivity(MiruMap(call.arguments, @"activity")));
    result(nil);
  } else if ([call.method isEqualToString:@"clear"]) {
    self.presence->Clear();
    result(nil);
  } else {
    result(FlutterMethodNotImplemented);
    return;
  }
  [self pump];
}

@end
