# Third-Party Notices

Sasu Private Cloud is built on these Swift packages, fetched by Swift Package Manager when Sasu is built. None of their source is kept in this repository.

| Package | What Sasu uses it for | License |
|---|---|---|
| [tinfoil-swift](https://github.com/tinfoilsh/tinfoil-swift) | Verifies Tinfoil's enclave and seals requests to it | Apache 2.0 |
| [tinfoil-go](https://github.com/tinfoilsh/tinfoil-go) | The attestation verifier, as the TinfoilGo binary framework inside tinfoil-swift | See its repository |
| [encrypted-http-body-protocol](https://github.com/tinfoilsh/encrypted-http-body-protocol) | Seals request and response bodies | MIT |
| [openai-swift-fork](https://github.com/tinfoilsh/openai-swift-fork) | A dependency of tinfoil-swift (MacPaw's OpenAI client) | MIT |
| [swift-crypto](https://github.com/apple/swift-crypto) | A dependency of the packages above | Apache 2.0 |
| [swift-asn1](https://github.com/apple/swift-asn1) | A dependency of swift-crypto | Apache 2.0 |
| [swift-http-types](https://github.com/apple/swift-http-types) | A dependency of the packages above | Apache 2.0 |
| [swift-openapi-runtime](https://github.com/apple/swift-openapi-runtime) | A dependency of openai-swift-fork | Apache 2.0 |
