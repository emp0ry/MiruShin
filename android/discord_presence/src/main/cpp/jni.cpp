#include <jni.h>

#include <string>
#include <vector>

#include "discord_presence.h"

using mirushin::DiscordActivity;
using mirushin::DiscordFailure;
using mirushin::DiscordPresence;
using mirushin::DiscordTokens;

namespace {

JavaVM* g_vm = nullptr;
jclass g_class = nullptr;
jmethodID g_tokens = nullptr;
jmethodID g_user = nullptr;
jmethodID g_rejected = nullptr;
// Kotlin uses this object on the main thread only.
DiscordPresence* g_presence = nullptr;

JNIEnv* Env() {
  JNIEnv* env = nullptr;
  g_vm->GetEnv(reinterpret_cast<void**>(&env), JNI_VERSION_1_6);
  return env;
}

// Titles can contain characters outside modified UTF-8, so strings cross the
// boundary as UTF-8 bytes.
std::string ToString(JNIEnv* env, jbyteArray value) {
  if (value == nullptr) return {};
  std::string result(static_cast<size_t>(env->GetArrayLength(value)), '\0');
  env->GetByteArrayRegion(value, 0, static_cast<jsize>(result.size()),
                          reinterpret_cast<jbyte*>(result.data()));
  return result;
}

jbyteArray ToBytes(JNIEnv* env, const std::string& value) {
  const auto size = static_cast<jsize>(value.size());
  jbyteArray result = env->NewByteArray(size);
  env->SetByteArrayRegion(result, 0, size,
                          reinterpret_cast<const jbyte*>(value.data()));
  return result;
}

DiscordPresence::TokensCallback Reply(jint request) {
  return [request](DiscordFailure failure, DiscordTokens tokens) {
    JNIEnv* env = Env();
    jbyteArray access = ToBytes(env, tokens.access);
    jbyteArray refresh = ToBytes(env, tokens.refresh);
    env->CallStaticVoidMethod(g_class, g_tokens, request,
                              static_cast<jint>(failure), access, refresh,
                              static_cast<jint>(tokens.expires_in));
    env->DeleteLocalRef(access);
    env->DeleteLocalRef(refresh);
  };
}

}  // namespace

extern "C" {

JNIEXPORT jint JNI_OnLoad(JavaVM* vm, void*) {
  g_vm = vm;
  JNIEnv* env = Env();
  jclass local = env->FindClass("com/emp0ry/mirushin/discord/DiscordPresence");
  if (local == nullptr) return JNI_ERR;
  g_class = static_cast<jclass>(env->NewGlobalRef(local));
  g_tokens = env->GetStaticMethodID(g_class, "onTokens", "(II[B[BI)V");
  g_user = env->GetStaticMethodID(g_class, "onUser", "([B)V");
  g_rejected = env->GetStaticMethodID(g_class, "onRejected", "()V");
  if (g_tokens == nullptr || g_user == nullptr || g_rejected == nullptr) {
    return JNI_ERR;
  }
  return JNI_VERSION_1_6;
}

JNIEXPORT void JNICALL
Java_com_emp0ry_mirushin_discord_DiscordPresence_nativeCreate(
    JNIEnv*, jclass, jlong application_id) {
  if (g_presence != nullptr) return;
  g_presence = new DiscordPresence(static_cast<uint64_t>(application_id));
  g_presence->on_user = [](std::string name) {
    JNIEnv* env = Env();
    jbyteArray value = ToBytes(env, name);
    env->CallStaticVoidMethod(g_class, g_user, value);
    env->DeleteLocalRef(value);
  };
  g_presence->on_rejected = [] {
    Env()->CallStaticVoidMethod(g_class, g_rejected);
  };
}

JNIEXPORT void JNICALL
Java_com_emp0ry_mirushin_discord_DiscordPresence_nativeSignIn(
    JNIEnv*, jclass, jint request) {
  g_presence->SignIn(Reply(request));
}

JNIEXPORT void JNICALL
Java_com_emp0ry_mirushin_discord_DiscordPresence_nativeRefresh(
    JNIEnv* env, jclass, jint request, jbyteArray token) {
  g_presence->Refresh(ToString(env, token), Reply(request));
}

// The order of `fields` matches DiscordPresence.show in Kotlin.
JNIEXPORT void JNICALL
Java_com_emp0ry_mirushin_discord_DiscordPresence_nativeShow(
    JNIEnv* env, jclass, jbyteArray token, jint type, jobjectArray fields,
    jlong start, jlong end) {
  const jsize count = env->GetArrayLength(fields);
  std::vector<std::string> values;
  for (jsize i = 0; i < count; ++i) {
    auto item = static_cast<jbyteArray>(env->GetObjectArrayElement(fields, i));
    values.push_back(ToString(env, item));
    env->DeleteLocalRef(item);
  }
  if (values.size() < 11) return;
  DiscordActivity activity;
  activity.type = type;
  activity.start = start;
  activity.end = end;
  std::string* const targets[] = {
      &activity.name,        &activity.details,    &activity.details_url,
      &activity.state,       &activity.state_url,  &activity.large_image,
      &activity.large_text,  &activity.large_url,  &activity.small_image,
      &activity.small_text,  &activity.small_url,
  };
  size_t index = 0;
  for (std::string* target : targets) *target = std::move(values[index++]);
  for (; index + 1 < values.size(); index += 2) {
    activity.buttons.emplace_back(std::move(values[index]),
                                  std::move(values[index + 1]));
  }
  std::optional<std::string> access;
  if (token != nullptr) access = ToString(env, token);
  g_presence->Show(access, std::move(activity));
}

JNIEXPORT void JNICALL
Java_com_emp0ry_mirushin_discord_DiscordPresence_nativeClear(JNIEnv*, jclass) {
  g_presence->Clear();
}

JNIEXPORT jboolean JNICALL
Java_com_emp0ry_mirushin_discord_DiscordPresence_nativePump(JNIEnv*, jclass) {
  return g_presence->Pump() ? JNI_TRUE : JNI_FALSE;
}

}  // extern "C"
