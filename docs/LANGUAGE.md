# Elixir language support

A service is written in a subset of Elixir. `mix test` runs your Elixir code on the BEAM;
`mix jam.build` translates the same code to Rust and builds the `.jam` that the chain runs.
Code that the translation does not support fails at `mix compile`, with the line and
what to use instead. `mix test.e2e` runs every probe of this page on both and checks
that they give the same result, or fail on both.

This page is generated from the compiler and the probes, with Elixir 1.20.5: it
lists every public function of the standard modules of that version. Regenerate it with
`MIX_ENV=test mix run -e 'File.write!("docs/LANGUAGE.md", JamixirSDK.Language.page())'`.

## Limits

- **Integers** are 64-bit: from −2⁶³ to 2⁶⁴−1. A result outside that range raises
  `ArithmeticError` on the BEAM and ends the invocation on the PVM, as do a division by zero
  and a shift outside 0–63. Larger integers are possible in software but not implemented.
- **Recursion**: a function that calls itself as its last step runs as a loop, with no limit.
  Other calls that are still pending count against the stack: one per 4 KiB. The default stack,
  4 MiB, allows 1023 nested calls; `use JamixirSDK.Service, stack: 16_773_120` allows 4094.
  A larger stack costs no gas. Both runtimes stop at the same depth.
- **Lists** are arrays in the PVM. Adding to the front, `[x | list]`, copies the list, so
  building a long list that way costs gas in proportion to the square of its length
  (about 66 gas per element already in the list). `Enum.map/2`, `for` and `list ++ [x]`
  at the end of a loop are linear.
- **Maps and sets** iterate in sorted key order on both runtimes. `inspect/1` prints all
  the elements, with maps sorted.
- **Strings** are UTF-8 binaries. `String.length/1`, `slice/3`, `reverse/1` and padding count
  graphemes; `trim` and `split/1` use Elixir's whitespace. Letter case follows Rust's Unicode tables.
- **Floats** do not exist in the PVM. Use integers scaled by a power of ten.

## Constructs

| Construct | Status | Notes | Probes |
|---|---|---|---|
| Pattern matching with `=`: integers, atoms, binaries, tuples, lists, `[head | tail]` | Works |  | `tuple_return_pattern` `list_head_tail_match` `binary_rest_match` |
| Function heads with several clauses, literals and guards | Works | Guards: comparisons, `and`/`or`, `in` with a list or range, `rem/2`, `byte_size/1`, `is_integer/1` and other type tests | `literal_clauses` `guards_ranges` `guard_in_list` `guard_is_types` `guard_rem` `guard_in_range` |
| Map patterns: `%{key: value}` in function heads and `case` | Works | Values in the pattern must be literals or variables | `map_pattern_head` `map_pattern_guard` `case_map_pattern` |
| `case`, `cond`, `if`, `unless`, `with` and `else` | Works |  | `case_guard` `with_else_multi` `unless_else` `cond_no_match` |
| The pin operator `^` | Works |  | `pin_operator` |
| Default arguments `\\` | Works |  | `default_argument` |
| Recursion that calls itself last (tail calls) | Works | Runs as a loop: no limit on depth | `tail_loop` `recursion_tail_case` `recursion_tail_cons` `recursion_tail_if_with` |
| Other recursion, including two functions that call each other | Works | At most one pending call per 4 KiB of stack: 1023 levels with the default 4 MiB (see Limits) | `recursion_non_tail` `recursion_mutual` `recursion_build_list` `stack_depth` |
| Anonymous functions, closures, `&` captures, functions in variables and arguments | Works |  | `anonymous_function` `closure_returned` `closure_two_vars` `higher_order_capture` `recursion_fn_var_reduce` `fn_returning_fn` |
| Pipes `|>` and `then/2` | Works |  | `pipe_kernel` `recursion_then` |
| Lists: literals, `[x | rest]` to build, `++`, `--` | Works | Adding to the front copies the list: see Limits | `build_list` `recursion_cons_many` `list_concat` `list_subtract` |
| Maps: literals, `m.key`, `m[key]`, `%{m | key: value}`, iteration | Works | Iteration is in sorted key order | `map_literal_get` `map_put_access` `map_update_syntax` `map_iteration_order_binary` |
| Tuples and atoms | Works |  | `tuple_functions` `atoms_as_values` `atom_order` `atom_in_tuple` |
| Strings: interpolation, `<>`, comparison, `~s` and `~c` sigils | Works | Interpolation takes integers, binaries and atoms | `string_interpolation` `atom_interpolation` `string_compare` `sigil_and_charlist` |
| Binaries: construction and patterns with sizes, `binary-size(n)`, endianness, `signed` | Works |  | `binary_size_from_field` `size_16` `binary_size_var_in_case` `signed_fields` `build_big_endian` |
| Binary segments that are not whole bytes (`::4`) | Not yet | Match whole bytes and use `&&&` and `>>>` | `bit_fields` |
| `for` comprehensions: filters, several generators, `into:`, `reduce:`, binary generators | Works |  | `for_filter` `for_two_generators` `for_into_map` `for_reduce` `for_over_binary` `map_comprehension_filter` |
| Module attributes `@name` | Works |  | `module_attribute_list` `module_attribute_map` |
| Code in other modules with `use JamixirSDK.Helpers` | Works | Helpers can call each other | `other_module_call` `import_other_module` `helper_chain_ordered` |
| `raise/1,2` and `exit/1` | Works | The invocation ends with a panic | `raise` `raise_message` |
| `try`, `rescue`, `catch`, `throw` | Never | The PVM has no unwinding. Return `{:ok, value}` or `{:error, reason}` | `try_rescue` `throw_catch` |
| `defstruct` and project structs | Never | Declare a `schema`: it has a JAM wire layout | `defstruct` |
| `Stream` | Not yet | Use `Enum` over a bounded range | `stream` |
| Integers beyond 64 bits | Not yet | Values from −2⁶³ to 2⁶⁴−1 (see Limits) | `integer_beyond_u64` |
| Floats | Not yet | The PVM has no floating point; use scaled integers |  |
| Processes, `send`, `receive`, `GenServer`, `Task`, `Agent`, `:ets` | Never | An invocation is one call with no scheduler; state lives in `Storage` |  |
| `IO`, `File`, `System`, clocks, random numbers | Never | Every validator must compute the same result; use `Host.log/2`, preimages, `ctx.slot`, `Host.entropy/0` | `enum_random` `erlang_rand` |
| Protocols, `defimpl`, behaviours of your own, macros of your own | Not yet |  |  |
| Regular expressions, dates and times, `Float`, `Range` functions, `Access` beyond `get` | Not yet |  |  |

## Standard library

**Works** is in the compiler's allowlist and a probe uses it. **Never** cannot work in a JAM
service, for the reason given. **Not yet** could work but is not implemented. Functions of the
SDK (`Storage`, `Host`, `Crypto`, `Bytes`, `Math`, `Codec`) are in [HOST_CALLS.md](HOST_CALLS.md).

### Kernel
- **Works:** `!`, `!=`, `!==`, `&&`, `*`, `**`, `+`, `++`, `-`, `--`, `..`, `..//`, `<`, `<=`, `<>`, `==`, `===`, `>`, `>=`, `@`, `abs`, `and`, `binary_part`, `byte_size`, `def`, `defmodule`, `defp`, `div`, `elem`, `exit`, `hd`, `if`, `in`, `inspect`, `is_atom`, `is_binary`, `is_boolean`, `is_integer`, `is_list`, `is_map`, `is_nil`, `is_tuple`, `length`, `map_size`, `max`, `min`, `not`, `or`, `put_elem`, `raise`, `rem`, `sigil_c`, `sigil_s`, `then`, `tl`, `to_string`, `tuple_size`, `use`, `|>`, `||`
- **Never:** `apply`, `function_exported?`, `macro_exported?`: the compiler must see every call; a module or function chosen at run time cannot be compiled
- **Never:** `binding`, `dbg`: debugging helpers of the BEAM
- **Never:** `is_float`, `is_number`, `ceil`, `floor`, `round`, `trunc`, `/`: no floats (see Limits)
- **Never:** `is_pid`, `is_port`, `is_reference`, `is_function`: the PVM has no such values
- **Never:** `sigil_r`, `sigil_D`, `sigil_T`, `sigil_N`, `sigil_U`: regular expressions and dates are not implemented
- **Never:** `spawn`, `spawn_link`, `spawn_monitor`, `send`, `self`, `node`, `make_ref`: no processes: an invocation is one call that runs to the end
- **Never:** `struct`, `struct!`, `is_struct`, `is_exception`, `defexception`, `defprotocol`, `defimpl`, `defstruct`: structs are `schema` declarations; protocols are not implemented
- **Never:** `throw`: the PVM has no unwinding: nothing could catch it
- **Not yet:** `=~`, `alias!`, `binary_slice`, `bit_size`, `defdelegate`, `defguard`, `defguardp`, `defmacro`, `defmacrop`, `defoverridable`, `destructure`, `get_and_update_in`, `get_in`, `is_bitstring`, `is_map_key`, `is_non_struct_map`, `match?`, `pop_in`, `put_in`, `reraise`, `sigil_C`, `sigil_R`, `sigil_S`, `sigil_W`, `sigil_w`, `tap`, `to_char_list`, `to_charlist`, `to_timeout`, `update_in`, `var!`

### Enum
- **Works:** `all?`, `any?`, `at`, `chunk_every`, `count`, `dedup`, `drop`, `drop_while`, `each`, `empty?`, `filter`, `find`, `find_index`, `flat_map`, `frequencies`, `group_by`, `into`, `join`, `map`, `map_join`, `map_reduce`, `max`, `max_by`, `member?`, `min`, `min_by`, `reduce`, `reduce_while`, `reject`, `reverse`, `scan`, `slice`, `sort`, `sort_by`, `split`, `split_with`, `sum`, `take`, `take_while`, `to_list`, `uniq`, `uniq_by`, `with_index`, `zip`
- **Never:** `random`, `shuffle`, `take_random`: validators would get different results; use Host.entropy/0
- **Not yet:** `chunk_by`, `chunk_while`, `concat`, `count_until`, `dedup_by`, `drop_every`, `fetch`, `fetch!`, `find_value`, `flat_map_reduce`, `frequencies_by`, `intersperse`, `map_every`, `map_intersperse`, `min_max`, `min_max_by`, `product`, `product_by`, `reverse_slice`, `slide`, `split_while`, `sum_by`, `take_every`, `unzip`, `zip_reduce`, `zip_with`

### List
- **Works:** `delete`, `delete_at`, `duplicate`, `first`, `flatten`, `insert_at`, `keyfind`, `last`, `replace_at`
- **Not yet:** `ascii_printable?`, `ends_with?`, `first!`, `foldl`, `foldr`, `improper?`, `keydelete`, `keyfind!`, `keymember?`, `keyreplace`, `keysort`, `keystore`, `keytake`, `last!`, `myers_difference`, `pop_at`, `starts_with?`, `to_atom`, `to_charlist`, `to_existing_atom`, `to_float`, `to_integer`, `to_string`, `to_tuple`, `update_at`, `wrap`

### Map
- **Works:** `delete`, `drop`, `fetch`, `fetch!`, `get`, `has_key?`, `keys`, `merge`, `new`, `put`, `put_new`, `take`, `to_list`, `update`, `update!`, `values`
- **Not yet:** `equal?`, `filter`, `from_keys`, `from_struct`, `get_and_update`, `get_and_update!`, `get_lazy`, `intersect`, `pop`, `pop!`, `pop_lazy`, `put_new_lazy`, `reject`, `replace`, `replace!`, `replace_lazy`, `split`, `split_with`

### Keyword
- **Works:** `get`
- **Not yet:** `delete`, `delete_first`, `drop`, `equal?`, `fetch`, `fetch!`, `filter`, `from_keys`, `get_and_update`, `get_and_update!`, `get_lazy`, `get_values`, `has_key?`, `intersect`, `keys`, `keyword?`, `merge`, `new`, `pop`, `pop!`, `pop_first`, `pop_lazy`, `pop_values`, `put`, `put_new`, `put_new_lazy`, `reject`, `replace`, `replace!`, `replace_lazy`, `split`, `split_with`, `take`, `to_list`, `update`, `update!`, `validate`, `validate!`, `values`

### MapSet
- **Works:** `delete`, `member?`, `new`, `put`, `size`, `to_list`
- **Not yet:** `difference`, `disjoint?`, `equal?`, `filter`, `intersection`, `reject`, `split_with`, `subset?`, `symmetric_difference`, `union`

### Tuple
- **Works:** `to_list`
- **Not yet:** `delete_at`, `duplicate`, `insert_at`, `product`, `sum`

### String
- **Works:** `contains?`, `downcase`, `duplicate`, `ends_with?`, `graphemes`, `length`, `pad_leading`, `pad_trailing`, `replace`, `reverse`, `slice`, `split`, `starts_with?`, `to_integer`, `trim`, `trim_leading`, `trim_trailing`, `upcase`
- **Never:** `jaro_distance`, `bag_distance`: they return floats
- **Never:** `to_float`, `to_atom`, `to_existing_atom`, `to_charlist`: no floats, no atoms made at run time, no charlists
- **Not yet:** `at`, `byte_slice`, `capitalize`, `chunk`, `codepoints`, `count`, `equivalent?`, `first`, `last`, `match?`, `myers_difference`, `next_codepoint`, `next_grapheme`, `next_grapheme_size`, `normalize`, `printable?`, `replace_invalid`, `replace_leading`, `replace_prefix`, `replace_suffix`, `replace_trailing`, `split_at`, `splitter`, `valid?`

### Integer
- **Works:** `digits`, `floor_div`, `mod`, `parse`, `pow`, `to_string`
- **Never:** `to_charlist`: charlists are lists of integers; build them with a list
- **Not yet:** `ceil_div`, `extended_gcd`, `gcd`, `is_even`, `is_odd`, `popcount`, `undigits`

### Atom
- **Works:** `to_string`
- **Not yet:** `to_charlist`

### Bitwise
- **Works:** `&&&`, `<<<`, `>>>`, `^^^`, `band`, `bor`, `bsl`, `bsr`, `bxor`, `|||`
- **Not yet:** `bnot`, `~~~`

### Base
- **Works:** `encode16`
- **Not yet:** `decode16`, `decode16!`, `decode32`, `decode32!`, `decode64`, `decode64!`, `encode32`, `encode64`, `hex_decode32`, `hex_decode32!`, `hex_encode32`, `hex_valid32?`, `url_decode64`, `url_decode64!`, `url_encode64`, `url_valid64?`, `valid16?`, `valid32?`, `valid64?`

## Probe results

| Probe | Status | Coverage or alternative |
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
| `stack_depth` | Works | 4 input(s) |
| `sub_var_then_compare` | Works | 2 input(s) |
| `sub_then_add_back` | Works | 1 input(s) |
| `negate_var` | Works | 1 input(s) |
| `signed_compare` | Works | 1 input(s) |
| `u64_max_minus_one` | Works | 2 input(s) |
| `u64_above_i64` | Works | 2 input(s) |
| `literal_max_minus` | Works | 2 input(s) |
| `abs_i64_min` | Works | 1 input(s) |
| `signed_rem` | Works | 1 input(s) |
| `floor_div` | Works | 1 input(s) |
| `bsr_negative` | Works | 1 input(s) |
| `band_negative` | Works | 1 input(s) |
| `pow_negative_base` | Works | 1 input(s) |
| `negative_to_string` | Works | 1 input(s) |
| `sum_overflow` | Works | 2 input(s) |
| `mixed_add_overflow` | Works | 1 input(s) |
| `mul_u64_edge` | Works | 2 input(s) |
| `shift_left_overflow` | Works | 1 input(s) |
| `large_u64_div` | Works | 1 input(s) |
| `tail_loop` | Works | 3 input(s) |
| `build_list` | Works | 2 input(s) |
| `recursion_100` | Works | 5 input(s) |
| `tail_with_case` | Works | 1 input(s) |
| `atom_in_tuple` | Works | 2 input(s) |
| `atom_member` | Works | 2 input(s) |
| `atom_to_string` | Works | 2 input(s) |
| `atom_order` | Works | 2 input(s) |
| `atom_interpolation` | Works | 2 input(s) |
| `size_16` | Works | 1 input(s) |
| `size_too_big` | Works | 1 input(s) |
| `default_big_endian` | Works | 1 input(s) |
| `signed_field` | Works | 1 input(s) |
| `build_big_endian` | Works | 1 input(s) |
| `case_binary_head` | Works | 3 input(s) |
| `binary_size_var_in_case` | Works | 2 input(s) |
| `map_40_keys` | Works | 1 input(s) |
| `map_iteration_order_binary` | Works | 1 input(s) |
| `map_has_key_merge` | Works | 1 input(s) |
| `map_nested` | Works | 1 input(s) |
| `map_comprehension_filter` | Works | 1 input(s) |
| `map_fetch` | Works | 1 input(s) |
| `map_update_bang` | Works | 1 input(s) |
| `string_length_accent` | Works | 1 input(s) |
| `string_upcase_unicode` | Works | 1 input(s) |
| `string_reverse_combining` | Works | 1 input(s) |
| `string_split_whitespace` | Works | 1 input(s) |
| `string_split_empty_parts` | Works | 1 input(s) |
| `string_slice_negative` | Works | 1 input(s) |
| `string_to_integer_negative` | Works | 2 input(s) |
| `integer_parse` | Works | 2 input(s) |
| `inspect_list` | Works | 1 input(s) |
| `inspect_tuple` | Works | 1 input(s) |
| `inspect_binary` | Works | 1 input(s) |
| `string_pad` | Works | 1 input(s) |
| `string_duplicate` | Works | 1 input(s) |
| `sort_custom_fn` | Works | 2 input(s) |
| `sort_by_stable` | Works | 1 input(s) |
| `max_empty` | Works | 2 input(s) |
| `at_negative` | Works | 1 input(s) |
| `min_max_by` | Works | 2 input(s) |
| `dedup_scan` | Works | 1 input(s) |
| `split_with` | Works | 1 input(s) |
| `chunk_step_discard` | Works | 1 input(s) |
| `list_ops` | Works | 1 input(s) |
| `reduce_capture_plus` | Works | 1 input(s) |
| `slice_range` | Works | 1 input(s) |
| `closure_two_vars` | Works | 1 input(s) |
| `higher_order_capture` | Works | 1 input(s) |
| `then` | Works | 1 input(s) |
| `fn_returning_fn` | Works | 1 input(s) |
| `guard_rem` | Works | 2 input(s) |
| `guard_byte_size` | Works | 2 input(s) |
| `guard_in_range` | Works | 2 input(s) |
| `case_guard` | Works | 2 input(s) |
| `map_pattern_head` | Works | 2 input(s) |
| `raise_message` | Works | 2 input(s) |
| `with_else_multi` | Works | 3 input(s) |
| `helper_chain_ordered` | Works | 1 input(s) |
| `recursion_tail_hash_loop` | Works | 2 input(s) |
| `recursion_tail_case` | Works | 2 input(s) |
| `recursion_tail_cons` | Works | 2 input(s) |
| `recursion_tail_if_with` | Works | 1 input(s) |
| `recursion_non_tail` | Works | 5 input(s) |
| `recursion_mutual` | Works | 4 input(s) |
| `recursion_build_list` | Works | 2 input(s) |
| `recursion_cons_many` | Works | 1 input(s) |
| `recursion_closure_var_map` | Works | 1 input(s) |
| `recursion_capture_to_helper` | Works | 1 input(s) |
| `recursion_fn_var_reduce` | Works | 1 input(s) |
| `recursion_fn_var_filter` | Works | 1 input(s) |
| `recursion_then` | Works | 1 input(s) |
| `map_put_new_take_drop` | Works | 1 input(s) |
| `list_delete_at` | Works | 1 input(s) |
| `string_case_and_edges` | Works | 2 input(s) |
| `string_trim_nonbreaking` | Works | 2 input(s) |
| `string_graphemes_pad_trailing` | Works | 1 input(s) |
| `integer_mod_floor_div` | Works | 2 input(s) |
| `enum_reject_while_index` | Works | 1 input(s) |
| `enum_uniq_by_map_join` | Works | 2 input(s) |
| `inspect_values` | Works | 1 input(s) |
| `inspect_escapes` | Works | 3 input(s) |
| `signed_fields` | Works | 2 input(s) |
| `map_pattern_guard` | Works | 2 input(s) |
| `case_map_pattern` | Works | 2 input(s) |
| `mixed_map` | Never | A map holds one value type in the PVM. Declare a schema for records. |
| `comparisons_and_type_guards` | Works | 2 input(s) |
| `exit_reason` | Works | 2 input(s) |
| `enum_any_all_min_by` | Works | 2 input(s) |
| `map_to_list_mapset_ops` | Works | 1 input(s) |
| `bitwise_functions` | Works | 1 input(s) |
| `strict_equality` | Works | 2 input(s) |
| `mixed_list` | Never | A list holds one type in the PVM. Use a tuple. |
| `bitwise_xor_operator` | Works | 1 input(s) |
| `map_transfers_tail_loop` | Works | 2 input(s) |
| `map_transfers_reduce_tuple` | Works | 2 input(s) |
| `map_transfers_tuple_params` | Works | 2 input(s) |
