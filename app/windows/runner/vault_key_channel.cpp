#include "vault_key_channel.h"

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <windows.h>
#include <wincrypt.h>

#include <cstdint>
#include <memory>
#include <vector>

namespace {
using Value = flutter::EncodableValue;
using Bytes = std::vector<uint8_t>;

void HandleKeyCall(const flutter::MethodCall<Value>& call,
                   std::unique_ptr<flutter::MethodResult<Value>> result) {
  const bool wrap = call.method_name() == "wrap";
  if (!wrap && call.method_name() != "unwrap") {
    result->NotImplemented();
    return;
  }
  const auto* bytes = call.arguments() == nullptr
                          ? nullptr
                          : std::get_if<Bytes>(call.arguments());
  if (bytes == nullptr || bytes->empty() || bytes->size() > 16384 ||
      (wrap && bytes->size() != 32)) {
    result->Error("invalid_key", "Invalid vault key data.");
    return;
  }

  Bytes input_copy(*bytes);
  DATA_BLOB input{static_cast<DWORD>(input_copy.size()), input_copy.data()};
  DATA_BLOB output{};
  // No CRYPTPROTECT_LOCAL_MACHINE flag: only this Windows user may unwrap.
  const BOOL success =
      wrap ? CryptProtectData(&input, L"Family Vault local key v1", nullptr,
                             nullptr, nullptr, CRYPTPROTECT_UI_FORBIDDEN,
                             &output)
           : CryptUnprotectData(&input, nullptr, nullptr, nullptr, nullptr,
                               CRYPTPROTECT_UI_FORBIDDEN, &output);
  SecureZeroMemory(input_copy.data(), input_copy.size());
  if (!success) {
    result->Error("device_key_failed",
                  "Windows could not protect or open the vault key.");
    return;
  }
  if (output.pbData == nullptr || output.cbData == 0 ||
      (!wrap && output.cbData != 32)) {
    if (output.pbData != nullptr) {
      SecureZeroMemory(output.pbData, output.cbData);
      LocalFree(output.pbData);
    }
    result->Error("invalid_key", "Invalid protected vault key.");
    return;
  }
  Value response(Bytes(output.pbData, output.pbData + output.cbData));
  SecureZeroMemory(output.pbData, output.cbData);
  LocalFree(output.pbData);
  result->Success(response);
  auto& response_bytes = std::get<Bytes>(response);
  SecureZeroMemory(response_bytes.data(), response_bytes.size());
}
}  // namespace

void RegisterVaultKeyChannel(flutter::BinaryMessenger* messenger) {
  flutter::MethodChannel<Value> channel(
      messenger, "family_vault/device_key",
      &flutter::StandardMethodCodec::GetInstance());
  channel.SetMethodCallHandler(HandleKeyCall);
}
