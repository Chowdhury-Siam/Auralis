# Auralis native host bindings

Use the matching ABI 1 core. The runtime contract is in [Application services](../../docs/APPLICATION_SERVICES.md), including the existing Music, Video, On Device and download queries, packed media, TDLib frames and event limits.

| Host | Build and entry point |
| --- | --- |
| Android Kotlin | Include the Java and Kotlin source directories from [kotlin](kotlin). Build its CMake target for each ABI with `AURALIS_CORE_LIBRARY` set to that ABI's core. Bundle `libauralis_core_jni.so`, `libauralis_core.so` and matching TDLib in the same app. Use `AuralisSession`, `MediaRepository` and `TelegramTransport` off the UI thread. Keep the `app.auralis.core.CoreNative` class and its native names when shrinking. |
| Windows C# | Reference [Auralis.Core.csproj](csharp/Auralis.Core.csproj) from a .NET 8 host. Put the signed matching core and dependencies in a trusted location and use the application's native library resolver if they are in a subdirectory. `AuralisSession` wraps application calls. `Native` exposes all ABI 1 imports for TDLib, media and platform glue. |
| macOS Swift | Add [AuralisSession.swift](swift/AuralisSession.swift) to the target and add `native/core/include` to the Clang import path. The module map supplies `AuralisCore` to Swift. Link and embed the signed matching core before launching. Use the session wrapper for application calls and the imported declarations for data-plane calls. |

Subscribe before reading initial state. Apply events with the current application generation, discarding events from earlier generations. After a reset reread the affected queries. Keep the captured generation with every in-flight command. A Telegram transport is distinct from the application handle. Give each authorized scope its own TDLib client and close that client before switching.

The Kotlin JNI bridge copies owned buffers and releases them. It copies TDLib's borrowed results before another poll. C# pointer-level imports and Swift C calls leave lifetime and ownership with the caller. Use `auralis_bytes_destroy` for owned buffers with the length returned by Rust. TDLib frame storage is borrowed until the next poll or close.

Windows DPAPI credential persistence is available through the application commands. Android uses the existing `VaultCipher`; macOS uses `KeychainVault` from the packaged adapter. Use the original app identity and app-private directory for in-place data migration. These bindings need platform hosts for the player, HTTP and Worker effects, permission grants and background lifecycle.

Run `tool/test_native_bindings.sh` on Linux after building the release core. It checks JNI declarations against Java, runs a JVM subprocess against the core and synthetic TDLib, and checks the C# imports against the C header.
