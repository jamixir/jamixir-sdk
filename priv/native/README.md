Compiled Gray Paper v0.8.1 rules, from the same source as the Jamixir node's PVM:

- `libjamixir_guest.a`: for the PVM, linked into the services that use it. The same on every system.
- `jamixir_sdk_nif-<cpu>-<system>.so`: for `JamixirSDK.Native`, on Linux x86-64 and macOS arm64.

MIT or Apache-2.0, at your option.
