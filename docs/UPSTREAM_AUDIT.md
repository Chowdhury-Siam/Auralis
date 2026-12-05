# TDLib and UI asset provenance

Auralis implements its Dart FFI integration against the official TDLib JSON interface and API schema. The project pins TDLib revision `a94b83d67ab4c8397c6245e541b31a4131ea2f79` (CMake version 1.8.68), licensed under the Boost Software License 1.0. The C++ build uses OpenSSL, zlib, and gperf. See the [TDLib license](https://github.com/tdlib/td/blob/a94b83d67ab4c8397c6245e541b31a4131ea2f79/LICENSE_1_0.txt), [C interface](https://core.telegram.org/tdlib/docs/td__json__client_8h.html), and [API schema](https://github.com/tdlib/td/blob/a94b83d67ab4c8397c6245e541b31a4131ea2f79/td/generate/scheme/td_api.tl).

Auralis generates its cover placeholders. The Windows UI uses the system-installed Segoe UI font. Material icons come from Flutter under Flutter's notice terms.
