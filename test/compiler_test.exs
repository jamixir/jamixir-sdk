defmodule JamixirSDK.CompilerTest do
  use ExUnit.Case, async: true

  alias JamixirSDK.Builder

  describe "Compile-time Validator" do
    test "rejects floating-point literals with clear JamixirSDK.CompileError" do
      assert_raise JamixirSDK.CompileError, ~r/Floating-point literal/, fn ->
        Code.compile_string("""
        defmodule BadFloatService do
          use JamixirSDK.Service
          def refine(_ctx, _payload) do
            _x = 3.14
            <<>>
          end
        end
        """)
      end
    end

    test "rejects BEAM process spawning" do
      assert_raise JamixirSDK.CompileError, ~r/Process spawning/, fn ->
        Code.compile_string("""
        defmodule BadSpawnService do
          use JamixirSDK.Service
          def refine(_ctx, _payload) do
            spawn(fn -> :ok end)
            <<>>
          end
        end
        """)
      end
    end

    test "rejects Storage writes inside refine/2 (GP v0.8.1 phase violation)" do
      assert_raise JamixirSDK.CompileError, ~r/only allowed during `accumulate`/, fn ->
        Code.compile_string("""
        defmodule BadPhaseStorageService do
          use JamixirSDK.Service
          storage do
            singleton :x, :u64, default: 0
          end
          def refine(_ctx, _payload) do
            Storage.put(:x, 1)
            <<>>
          end
        end
        """)
      end
    end

    test "rejects Host.export/1 inside accumulate/2 (GP v0.8.1 phase violation)" do
      assert_raise JamixirSDK.CompileError, ~r/only allowed in `refine`/, fn ->
        Code.compile_string("""
        defmodule BadPhaseExportService do
          use JamixirSDK.Service
          def accumulate(_ctx, _items) do
            Host.export(<<1, 2, 3>>)
            :ok
          end
        end
        """)
      end
    end

    test "rejects undeclared storage entries" do
      assert_raise JamixirSDK.CompileError, ~r/Undeclared storage entry/, fn ->
        Code.compile_string("""
        defmodule BadStorageNameService do
          use JamixirSDK.Service
          def accumulate(_ctx, _items) do
            Storage.get(:does_not_exist)
            :ok
          end
        end
        """)
      end
    end
  end

  describe "Rust Codegen" do
    test "emits valid no_std jam-pvm-common 0.2.0 Rust for all example modules" do
      for mod <- [
            JamixirSDK.Examples.HashChainService,
            JamixirSDK.Examples.CounterService,
            JamixirSDK.Examples.TokenService,
            JamixirSDK.Examples.AllowListAuthorizer
          ] do
        rust = Builder.emit_rust(mod)
        assert String.contains?(rust, "#![no_std]")
        assert String.contains?(rust, "extern crate alloc;")
      end

      hash_rust = Builder.emit_rust(JamixirSDK.Examples.HashChainService)
      assert String.contains?(hash_rust, "jam_pvm_common::declare_service!(ElixirService);")
      assert String.contains?(hash_rust, "blake2b_256")
      assert String.contains?(hash_rust, "1000u64")

      auth_rust = Builder.emit_rust(JamixirSDK.Examples.AllowListAuthorizer)
      assert String.contains?(auth_rust, "jam_pvm_common::declare_authorizer!(ElixirAuthorizer);")
      assert String.contains?(auth_rust, "is_authorized::auth_token()")
    end
  end
end
