# Elixir language support

Generated from the [service probes](https://github.com/jamixir/jamixir-sdk/blob/main/test/fixtures/probes.exs).
Each row covers the specific expressions, types and inputs in that fixture.
**Works** means `mix test.e2e` compares the simulator and JIP-9 PVM for every input,
including matching failures. **Not yet** identifies an unimplemented feature.
**Never** covers behavior incompatible with the execution model. Both kinds of
refusal must produce a source location and guidance during Elixir compilation.
The two cross-module probes opt in with `use JamixirSDK.Helpers`.

## Execution limits

- A PVM invocation runs to completion with no BEAM scheduler or persistent process memory.
  Processes, messages, `GenServer`, `Task`, `Agent`, `:ets` and `Registry` are unavailable.
  Use `Storage` for state and `Host.transfer/4` to reach other services.
- Validators must agree given the same input. Avoid `IO`, `File`, `System`, wall clocks and
  local random numbers. Use `Host.log/2`, preimages, the accumulation slot (`ctx.slot`)
  and protocol entropy (`Host.entropy/0`) where available.
- A panic terminates execution. Replace `try`, `rescue` and `catch` with explicit
  `{:ok, value}` and `{:error, reason}` branches for recoverable failures.
- Checked arithmetic accepts −2⁶³ through 2⁶⁴−1. Overflow traps. Arbitrary precision
  is possible in software but expensive. The PVM has no floating-point instructions.
  The SDK currently omits software floats for cost reasons. Use scaled integers.
- Direct non-tail recursion has a conservative limit of one nested call per KiB of
  configured stack (128 KiB by default). Large frames and mutual recursion can run
  out sooner. Prefer bounded reductions. See [#5](https://github.com/jamixir/jamixir-sdk/issues/5).
- Maps and sets iterate in sorted order. The probes cover homogeneous collections.
  Check each needed operation and argument form against the fixtures.

## Probe results

| Construct | Status | Coverage or alternative |
|---|---|---|
| `add_overflow_compare` | Works | 2 input(s) |
| `mul_overflow_compare` | Works | 2 input(s) |
| `sub_below_zero_compare` | Works | 2 input(s) |
| `sub_below_zero_value` | Works | 1 input(s) |
| `div_by_zero` | Works | 2 input(s) |
| `rem_by_zero` | Works | 2 input(s) |
| `negative_division` | Works | 1 input(s) |
| `negative_literal_abs` | Works | 1 input(s) |
| `integer_beyond_u64` | Not yet | Use checked 64-bit values ([#2](https://github.com/jamixir/jamixir-sdk/issues/2)). |
| `integer_pow` | Works | 2 input(s) |
| `pow_operator` | Works | 1 input(s) |
| `max_min` | Works | 1 input(s) |
| `bitwise` | Works | 1 input(s) |
| `shift_by_64` | Works | 2 input(s) |
| `integer_to_string` | Works | 1 input(s) |
| `string_to_integer` | Works | 1 input(s) |
| `integer_digits` | Works | 1 input(s) |
| `guards_ranges` | Works | 3 input(s) |
| `guard_in_list` | Works | 2 input(s) |
| `guard_is_types` | Works | 1 input(s) |
| `guard_and_or` | Works | 2 input(s) |
| `literal_clauses` | Works | 3 input(s) |
| `function_clause_error` | Works | 2 input(s) |
| `default_argument` | Works | 1 input(s) |
| `recursion` | Works | 1 input(s) |
| `tail_recursion_deep` | Works | 2 input(s) |
| `body_recursion_deep` | Works | 2 input(s) |
| `mutual_recursion` | Works | 2 input(s) |
| `list_recursion` | Works | 1 input(s) |
| `anonymous_function` | Works | 1 input(s) |
| `capture_operator` | Works | 1 input(s) |
| `capture_named` | Works | 1 input(s) |
| `function_as_argument` | Works | 1 input(s) |
| `closure_returned` | Works | 1 input(s) |
| `pipe_kernel` | Works | 1 input(s) |
| `other_module_call` | Works | 1 input(s) |
| `import_other_module` | Works | 1 input(s) |
| `module_attribute_list` | Works | 1 input(s) |
| `module_attribute_map` | Works | 2 input(s) |
| `case_no_match` | Works | 2 input(s) |
| `cond_no_match` | Works | 2 input(s) |
| `with_else` | Works | 2 input(s) |
| `unless_else` | Works | 2 input(s) |
| `pin_operator` | Works | 2 input(s) |
| `nil_default` | Works | 2 input(s) |
| `is_nil` | Works | 2 input(s) |
| `try_rescue` | Never | A trap ends the call. Return a result tuple. |
| `raise` | Works | 2 input(s) |
| `throw_catch` | Never | The PVM has no exception unwinding. |
| `atoms_as_values` | Works | 2 input(s) |
| `tuple_return_pattern` | Works | 1 input(s) |
| `list_head_tail_match` | Works | 1 input(s) |
| `list_concat` | Works | 1 input(s) |
| `list_subtract` | Works | 1 input(s) |
| `hd_tl` | Works | 1 input(s) |
| `enum_sort` | Works | 2 input(s) |
| `enum_sort_desc` | Works | 1 input(s) |
| `enum_sort_by` | Works | 1 input(s) |
| `enum_reverse` | Works | 1 input(s) |
| `enum_sum_max_min` | Works | 1 input(s) |
| `enum_at_default` | Works | 2 input(s) |
| `enum_zip` | Works | 1 input(s) |
| `enum_with_index` | Works | 1 input(s) |
| `enum_find` | Works | 2 input(s) |
| `enum_count_fn` | Works | 1 input(s) |
| `enum_member` | Works | 2 input(s) |
| `in_operator` | Works | 2 input(s) |
| `enum_uniq` | Works | 1 input(s) |
| `enum_take_drop` | Works | 1 input(s) |
| `enum_chunk_every` | Works | 1 input(s) |
| `enum_reduce_while` | Works | 1 input(s) |
| `enum_flat_map` | Works | 1 input(s) |
| `enum_map_reduce` | Works | 1 input(s) |
| `enum_group_by` | Works | 1 input(s) |
| `enum_frequencies` | Works | 2 input(s) |
| `enum_join` | Works | 1 input(s) |
| `enum_into_map` | Works | 1 input(s) |
| `enum_each` | Works | 1 input(s) |
| `enum_empty` | Works | 2 input(s) |
| `enum_slice_split` | Works | 1 input(s) |
| `list_functions` | Works | 1 input(s) |
| `list_keyfind` | Works | 1 input(s) |
| `range_step` | Works | 1 input(s) |
| `range_map_sum` | Works | 1 input(s) |
| `stream` | Not yet | Use a bounded range and eager Enum operations ([#10](https://github.com/jamixir/jamixir-sdk/issues/10)). |
| `for_filter` | Works | 1 input(s) |
| `for_reduce` | Works | 1 input(s) |
| `for_into_map` | Works | 1 input(s) |
| `for_two_generators` | Works | 1 input(s) |
| `for_over_binary` | Works | 1 input(s) |
| `map_literal_get` | Works | 1 input(s) |
| `map_put_access` | Works | 1 input(s) |
| `map_update_syntax` | Works | 1 input(s) |
| `map_integer_keys` | Works | 2 input(s) |
| `map_binary_keys` | Works | 1 input(s) |
| `map_functions` | Works | 1 input(s) |
| `map_pattern_match` | Works | 1 input(s) |
| `map_reduce_over` | Works | 1 input(s) |
| `keyword_list` | Works | 1 input(s) |
| `tuple_functions` | Works | 1 input(s) |
| `defstruct` | Not yet | Use a declared schema ([#7](https://github.com/jamixir/jamixir-sdk/issues/7)). |
| `mapset` | Works | 1 input(s) |
| `string_interpolation` | Works | 1 input(s) |
| `string_length_unicode` | Works | 1 input(s) |
| `string_functions` | Works | 1 input(s) |
| `string_split` | Works | 1 input(s) |
| `string_predicates` | Works | 2 input(s) |
| `string_slice` | Works | 1 input(s) |
| `sigil_and_charlist` | Works | 1 input(s) |
| `string_compare` | Works | 2 input(s) |
| `inspect_to_string` | Works | 1 input(s) |
| `binary_part` | Works | 1 input(s) |
| `binary_rest_match` | Works | 1 input(s) |
| `binary_size_from_field` | Works | 1 input(s) |
| `binary_too_short` | Works | 1 input(s) |
| `bit_fields` | Not yet | Match bytes and mask individual bits ([#4](https://github.com/jamixir/jamixir-sdk/issues/4)). |
| `binary_copy_big` | Works | 2 input(s) |
| `erlang_module_call` | Works | 1 input(s) |
| `base16` | Works | 1 input(s) |
| `sdk_crypto_sha256` | Works | 1 input(s) |
| `big_list` | Works | 2 input(s) |
| `enum_random` | Never | Use deterministic host entropy for selection ([#8](https://github.com/jamixir/jamixir-sdk/issues/8)). |
| `erlang_rand` | Never | BEAM process randomness cannot be reproduced by validators ([#8](https://github.com/jamixir/jamixir-sdk/issues/8)). |
| `deep_nesting_data` | Works | 1 input(s) |
| `stack_depth` | Works | 5 input(s) |

Regenerate with `MIX_ENV=test mix run -e 'File.write!("docs/LANGUAGE.md", JamixirSDK.Probes.language())'`.
Run `mix test` to verify the generated page and diagnostics, then `mix test.e2e` to check the results.
