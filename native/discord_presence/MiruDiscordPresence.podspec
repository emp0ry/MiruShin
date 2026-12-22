sdk = File.join(__dir__, 'sdk', 'discord_partner_sdk.xcframework')
raise 'The Discord Social SDK is missing. See docs/discord-mobile.md.' unless File.directory?(sdk)

Pod::Spec.new do |s|
  s.name = 'MiruDiscordPresence'
  s.version = '1.0.0'
  s.summary = 'Discord Rich Presence for MiruShin on iOS.'
  s.homepage = 'https://github.com/emp0ry/MiruShin'
  s.license = { :type => 'GPL-3.0' }
  s.author = 'emp0ry'
  s.source = { :path => '.' }
  s.platform = :ios, '15.1'
  s.source_files = 'discord_presence.{h,cpp}', 'ios/*.mm'
  s.private_header_files = 'discord_presence.h'
  s.vendored_frameworks = 'sdk/discord_partner_sdk.xcframework'
  s.dependency 'Flutter'
  s.libraries = 'c++'
  s.pod_target_xcconfig = {
    'CLANG_CXX_LANGUAGE_STANDARD' => 'c++20',
    'DEFINES_MODULE' => 'YES',
    # CocoaPods links the vendored framework only to the app.
    'OTHER_LDFLAGS' => '$(inherited) -framework discord_partner_sdk'
  }
end
