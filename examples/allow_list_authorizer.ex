defmodule JamixirSDK.Examples.AllowListAuthorizer do
  @moduledoc """
  A JAM Authorizer written in pure Elixir demonstrating binary pattern matching,
  `Host.auth_token/0`, `Host.auth_config/0`, and `Host.reject/1`.

  Authorizes work packages whose `auth_token` starts with version tag `0x01`
  followed by a 32-byte key whose BLAKE2b-256 hash matches `auth_config`
  (or matches `auth_config` directly when `auth_config` is empty / open mode).
  """

  use JamixirSDK.Authorizer, name: "AllowListAuthorizer"

  @impl true
  def is_authorized(_ctx) do
    token = Host.auth_token()
    expected_hash = Host.auth_config()

    case token do
      <<0x01, secret::binary-size(32)>> ->
        digest = Crypto.blake2b_256(secret)

        if byte_size(expected_hash) == 0 or Bytes.equal?(digest, expected_hash) do
          digest
        else
          Host.reject("unauthorized key")
        end

      _ ->
        Host.reject("invalid auth token format")
    end
  end
end
