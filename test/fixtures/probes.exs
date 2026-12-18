# {name, code outside the service, code inside it, body of refine(_ctx, payload), payloads in hex}
u = fn list ->
  Enum.map(list, fn n -> Base.encode16(<<n::little-unsigned-64>>, case: :lower) end)
end

two = fn pairs ->
  Enum.map(pairs, fn {a, b} ->
    Base.encode16(<<a::little-unsigned-64, b::little-unsigned-64>>, case: :lower)
  end)
end

max = 18_446_744_073_709_551_615
a = "<<a::little-unsigned-64>> = payload\n"
ab = "<<a::little-unsigned-64, b::little-unsigned-64>> = payload\n"
out = "|> Bytes.from_u64_le()"
h = fn text -> Base.encode16(text, case: :lower) end

[
  # Integers
  {"add_overflow_compare", "", "", ab <> ~S'if a + b > a, do: "bigger", else: "not bigger"',
   two.([{max, 1}, {1, 1}])},
  {"mul_overflow_compare", "", "", ab <> ~S'if a * b > a, do: "bigger", else: "not bigger"',
   two.([{4_611_686_018_427_387_904, 8}, {2, 3}])},
  {"sub_below_zero_compare", "", "", ab <> ~S'if a - b < 0, do: "negative", else: "not negative"',
   two.([{10, 11}, {10, 3}])},
  {"sub_below_zero_value", "", "", ab <> "(a - b) |> abs() #{out}", two.([{10, 11}])},
  {"div_by_zero", "", "", ab <> "div(a, b) #{out}", two.([{10, 0}, {10, 3}])},
  {"rem_by_zero", "", "", ab <> "rem(a, b) #{out}", two.([{10, 0}, {10, 3}])},
  {"negative_division", "", "", a <> "div(0 - a, 2) #{out}", u.([7])},
  {"negative_literal_abs", "", "", a <> "x = -5\nabs(x) + a #{out}", u.([1])},
  {"integer_beyond_u64", "", "", a <> "x = 18446744073709551616\nrem(x, 1000) + a #{out}",
   u.([1])},
  {"integer_pow", "", "", a <> "Integer.pow(2, a) #{out}", u.([10, 64])},
  {"pow_operator", "", "", a <> "2 ** a #{out}", u.([10])},
  {"max_min", "", "", ab <> "max(a, b) - min(a, b) #{out}", two.([{3, 9}])},
  {"bitwise", "", "", ab <> "((a &&& b) ||| (a <<< 2)) #{out}", two.([{12, 10}])},
  {"shift_by_64", "", "", a <> "(1 <<< a) #{out}", u.([64, 3])},
  {"integer_to_string", "", "", a <> "Integer.to_string(a)", u.([1234])},
  {"string_to_integer", "", "", ~S'String.to_integer(payload) |> Bytes.from_u64_le()',
   [Base.encode16("42", case: :lower)]},
  {"integer_digits", "", "", a <> "Integer.digits(a) |> length() #{out}", u.([12345])},
  # Guards and clauses
  {"guards_ranges", "",
   "defp classify(n) when n < 10, do: 1\ndefp classify(n) when n < 100, do: 2\ndefp classify(_), do: 3",
   a <> "classify(a) #{out}", u.([5, 50, 500])},
  {"guard_in_list", "", "defp small(n) when n in [1, 2, 3], do: 1\ndefp small(_), do: 0",
   a <> "small(a) #{out}", u.([2, 9])},
  {"guard_is_types", "",
   "defp kind(x) when is_binary(x), do: 1\ndefp kind(x) when is_integer(x), do: 2",
   a <> "(kind(payload) * 10 + kind(a)) #{out}", u.([1])},
  {"guard_and_or", "",
   "defp both(x, y) when x > 1 and (y < 5 or y > 100), do: 1\ndefp both(_, _), do: 0",
   ab <> "both(a, b) #{out}", two.([{2, 3}, {2, 50}])},
  {"literal_clauses", "", ~S'defp name(0), do: "zero"
defp name(1), do: "one"
defp name(_), do: "many"', a <> "name(a)", u.([0, 1, 7])},
  {"function_clause_error", "", "defp only_one(1), do: 1", a <> "only_one(a) #{out}", u.([1, 2])},
  {"default_argument", "", "defp add(x, y \\\\ 10), do: x + y", a <> "add(a) + add(a, 1) #{out}",
   u.([5])},
  # Recursion
  {"recursion", "", "defp fact(0), do: 1\ndefp fact(n), do: n * fact(n - 1)",
   a <> "fact(a) #{out}", u.([10])},
  {"tail_recursion_deep", "",
   "defp sum_to(0, acc), do: acc\ndefp sum_to(n, acc), do: sum_to(n - 1, acc + n)",
   a <> "sum_to(a, 0) #{out}", u.([10, 200_000])},
  {"body_recursion_deep", "", "defp count(0), do: 0\ndefp count(n), do: 1 + count(n - 1)",
   a <> "count(a) #{out}", u.([10, 100_000])},
  {"mutual_recursion", "",
   "defp even(0), do: 1\ndefp even(n), do: odd(n - 1)\ndefp odd(0), do: 0\ndefp odd(n), do: even(n - 1)",
   a <> "even(a) #{out}", u.([10, 7])},
  {"list_recursion", "", "defp total([]), do: 0\ndefp total([h | t]), do: h + total(t)",
   a <> "total([1, 2, a]) #{out}", u.([4])},
  # Functions
  {"anonymous_function", "", "", a <> "double = fn x -> x * 2 end\ndouble.(a) #{out}", u.([21])},
  {"capture_operator", "", "", a <> "Enum.map([1, 2, 3], &(&1 * a)) |> Enum.sum() #{out}",
   u.([2])},
  {"capture_named", "", "defp inc(x), do: x + 1",
   a <> "Enum.map([1, 2, 3], &inc/1) |> Enum.sum() #{out}", u.([0])},
  {"function_as_argument", "", "defp apply_twice(f, x), do: f.(f.(x))",
   a <> "apply_twice(fn x -> x + 3 end, a) #{out}", u.([1])},
  {"closure_returned", "", "defp adder(n), do: fn x -> x + n end", a <> "adder(a).(1) #{out}",
   u.([5])},
  {"pipe_kernel", "", "", a <> "a |> Kernel.+(1) |> Kernel.*(2) #{out}", u.([4])},
  {"other_module_call",
   "defmodule ProbeHelper do\n  use JamixirSDK.Helpers\n  def twice(x), do: x * 2\nend", "",
   a <> "ProbeHelper.twice(a) #{out}", u.([21])},
  {"import_other_module",
   "defmodule ProbeHelper2 do\n  use JamixirSDK.Helpers\n  def thrice(x), do: x * 3\nend",
   "import ProbeHelper2", a <> "thrice(a) #{out}", u.([3])},
  {"module_attribute_list", "", "@primes [2, 3, 5, 7]", a <> "Enum.sum(@primes) + a #{out}",
   u.([0])},
  {"module_attribute_map", "", "@names %{1 => \"one\", 2 => \"two\"}",
   a <> "Map.get(@names, a, \"none\")", u.([2, 9])},
  # Control flow
  {"case_no_match", "", "", a <> ~S'case a do
  1 -> "one"
end', u.([1, 2])},
  {"cond_no_match", "", "", a <> ~S'cond do
  a > 5 -> "big"
end', u.([9, 1])},
  {"with_else", "", "", a <> ~S'with true <- a > 1, true <- a < 10 do
  "in range"
else
  _ -> "out"
end', u.([5, 50])},
  {"unless_else", "", "", a <> ~S'unless a > 3, do: "small", else: "big"', u.([1, 9])},
  {"pin_operator", "", "", a <> ~S'x = 1
case a do
  ^x -> "one"
  _ -> "other"
end', u.([1, 2])},
  {"nil_default", "", "", a <> "(Enum.find([1, 2], fn v -> v > a end) || 7) #{out}", u.([0, 5])},
  {"is_nil", "", "",
   a <> ~S'if is_nil(Enum.find([1, 2], fn v -> v > a end)), do: "none", else: "some"',
   u.([0, 5])},
  {"try_rescue", "", "", a <> ~S'try do
  div(10, a) |> Bytes.from_u64_le()
rescue
  _ -> "rescued"
end', u.([0, 2])},
  {"raise", "", "", a <> ~S'if a == 0, do: raise("boom")
payload', u.([0, 1])},
  {"throw_catch", "", "", a <> ~S'try do
  throw(a)
catch
  x -> Bytes.from_u64_le(x)
end', u.([3])},
  {"atoms_as_values", "", "", a <> ~S'x = if a > 1, do: :big, else: :small
if x == :big, do: "B", else: "S"', u.([1, 5])},
  {"tuple_return_pattern", "", "defp split(n), do: {div(n, 10), rem(n, 10)}",
   a <> "{x, y} = split(a)\n(x * 100 + y) #{out}", u.([47])},
  # Lists and Enum
  {"list_head_tail_match", "", "", a <> "[h | t] = [a, 2, 3]\n(h + length(t)) #{out}", u.([10])},
  {"list_concat", "", "", a <> "length([1, 2] ++ [a]) #{out}", u.([3])},
  {"list_subtract", "", "", a <> "length([1, 2, 3, a] -- [2]) #{out}", u.([9])},
  {"hd_tl", "", "", a <> "(hd([a, 2]) + hd(tl([a, 2]))) #{out}", u.([5])},
  {"enum_sort", "", "", a <> "[3, 1, 2, a] |> Enum.sort() |> hd() #{out}", u.([0, 9])},
  {"enum_sort_desc", "", "", a <> "[3, 1, 2, a] |> Enum.sort(:desc) |> hd() #{out}", u.([9])},
  {"enum_sort_by", "", "",
   a <> "[{1, 9}, {2, a}] |> Enum.sort_by(fn {_, v} -> v end) |> hd() |> elem(0) #{out}",
   u.([1])},
  {"enum_reverse", "", "", a <> "[a, 2, 3] |> Enum.reverse() |> hd() #{out}", u.([1])},
  {"enum_sum_max_min", "", "",
   a <> "(Enum.sum([1, a]) + Enum.max([1, a]) + Enum.min([1, a])) #{out}", u.([5])},
  {"enum_at_default", "", "", a <> "Enum.at([10, 20, 30], a, 0) #{out}", u.([1, 10])},
  {"enum_zip", "", "",
   a <> "Enum.zip([1, 2], [3, a]) |> Enum.map(fn {x, y} -> x * y end) |> Enum.sum() #{out}",
   u.([4])},
  {"enum_with_index", "", "",
   a <> "[5, 6, a] |> Enum.with_index() |> Enum.map(fn {v, i} -> v * i end) |> Enum.sum() #{out}",
   u.([7])},
  {"enum_find", "", "", a <> "Enum.find([1, 2, 3], 0, fn x -> x > a end) #{out}", u.([1, 9])},
  {"enum_count_fn", "", "", a <> "Enum.count([1, 2, 3, 4], fn x -> x > a end) #{out}", u.([2])},
  {"enum_member", "", "", a <> ~S'if Enum.member?([1, 2, 3], a), do: "yes", else: "no"',
   u.([2, 9])},
  {"in_operator", "", "", a <> ~S'if a in [1, 2, 3], do: "yes", else: "no"', u.([2, 9])},
  {"enum_uniq", "", "", a <> "[1, 1, 2, a] |> Enum.uniq() |> length() #{out}", u.([2])},
  {"enum_take_drop", "", "",
   a <>
     "(Enum.take([1, 2, 3, 4], 2) |> Enum.sum()) + (Enum.drop([1, 2, 3, a], 3) |> Enum.sum()) #{out}",
   u.([10])},
  {"enum_chunk_every", "", "", a <> "[1, 2, 3, 4, a] |> Enum.chunk_every(2) |> length() #{out}",
   u.([5])},
  {"enum_reduce_while", "", "",
   a <>
     "Enum.reduce_while(1..100, 0, fn x, acc -> if acc + x > a, do: {:halt, acc}, else: {:cont, acc + x} end) #{out}",
   u.([10])},
  {"enum_flat_map", "", "",
   a <> "Enum.flat_map([1, 2], fn x -> [x, x * a] end) |> Enum.sum() #{out}", u.([10])},
  {"enum_map_reduce", "", "",
   a <> "{_, acc} = Enum.map_reduce([1, 2, 3], a, fn x, acc -> {x, acc + x} end)\nacc #{out}",
   u.([1])},
  {"enum_group_by", "", "",
   a <> "Enum.group_by([1, 2, 3, 4, a], fn x -> rem(x, 2) end) |> map_size() #{out}", u.([5])},
  {"enum_frequencies", "", "", a <> "Enum.frequencies([1, 1, a]) |> Map.get(1) #{out}",
   u.([1, 2])},
  {"enum_join", "", "", a <> ~S'Enum.join(["x", "y", Integer.to_string(a)], ",")', u.([3])},
  {"enum_into_map", "", "", a <> "Enum.into([{1, a}], %{}) |> Map.get(1) #{out}", u.([8])},
  {"enum_each", "", "", a <> "Enum.each([1, 2], fn _ -> :ok end)\npayload", u.([1])},
  {"enum_empty", "", "",
   a <> ~S'if Enum.empty?(Enum.filter([1, 2], fn x -> x > a end)), do: "empty", else: "some"',
   u.([0, 5])},
  {"enum_slice_split", "", "",
   a <> "{l, r} = Enum.split([1, 2, 3, a], 2)\n(Enum.sum(l) * 100 + Enum.sum(r)) #{out}",
   u.([4])},
  {"list_functions", "", "",
   a <>
     "(List.first([a, 2]) + List.last([1, a]) + length(List.duplicate(0, a)) + length(List.flatten([[1], [2, [a]]]))) #{out}",
   u.([3])},
  {"list_keyfind", "", "", a <> "{_, v} = List.keyfind([{:x, 1}, {:y, a}], :y, 0)\nv #{out}",
   u.([6])},
  {"range_step", "", "", a <> "Enum.sum(1..a//2) #{out}", u.([10])},
  {"range_map_sum", "", "", a <> "Enum.map(1..a, fn x -> x * x end) |> Enum.sum() #{out}",
   u.([10])},
  {"stream", "", "",
   a <> "Stream.map(1..1000, fn x -> x * a end) |> Enum.take(3) |> Enum.sum() #{out}", u.([2])},
  {"for_filter", "", "", a <> "for(x <- 1..a, rem(x, 2) == 0, do: x) |> Enum.sum() #{out}",
   u.([10])},
  {"for_reduce", "", "", a <> "for x <- [1, 2, 3], reduce: a do\n  acc -> acc + x\nend #{out}",
   u.([10])},
  {"for_into_map", "", "",
   a <> "for(x <- [1, 2, a], into: %{}, do: {x, x * 2}) |> map_size() #{out}", u.([3])},
  {"for_two_generators", "", "",
   a <> "for(x <- [1, 2], y <- [10, a], do: x * y) |> Enum.sum() #{out}", u.([20])},
  {"for_over_binary", "", "", "for(<<b <- payload>>, do: b) |> Enum.sum() #{out}",
   [Base.encode16(<<1, 2, 3, 250>>, case: :lower)]},
  # Maps, keywords, tuples, structs, MapSet
  {"map_literal_get", "", "", a <> "m = %{x: 1, y: a}\nMap.get(m, :y) #{out}", u.([7])},
  {"map_put_access", "", "", a <> "m = Map.put(%{}, :k, a)\nm[:k] #{out}", u.([7])},
  {"map_update_syntax", "", "", a <> "m = %{x: 1}\nm = %{m | x: a}\nm.x #{out}", u.([7])},
  {"map_integer_keys", "", "", a <> "m = %{1 => 10, 2 => 20}\nMap.get(m, a, 0) #{out}",
   u.([2, 9])},
  {"map_binary_keys", "", "", a <> "m = %{payload => a}\nMap.get(m, payload) #{out}", u.([4])},
  {"map_functions", "", "",
   a <>
     "m = Map.update(%{a: 1}, :a, 0, fn v -> v + a end)\n(Map.fetch!(m, :a) + map_size(Map.delete(m, :a)) + length(Map.keys(m))) #{out}",
   u.([5])},
  {"map_pattern_match", "", "", a <> "%{x: x} = %{x: a, y: 2}\nx #{out}", u.([3])},
  {"map_reduce_over", "", "",
   a <> "Enum.reduce(%{1 => a, 2 => 3}, 0, fn {_, v}, acc -> acc + v end) #{out}", u.([4])},
  {"keyword_list", "", "", a <> "opts = [x: 1, y: a]\nKeyword.get(opts, :y) #{out}", u.([9])},
  {"tuple_functions", "", "",
   a <>
     "t = {a, 2, 3}\n(elem(t, 0) + tuple_size(t) + elem(put_elem(t, 1, 10), 1) + length(Tuple.to_list(t))) #{out}",
   u.([1])},
  {"defstruct", "defmodule ProbePoint do\n  defstruct x: 0, y: 0\nend", "",
   a <> "p = %ProbePoint{x: a}\n(p.x + p.y) #{out}", u.([4])},
  {"mapset", "", "", a <> "MapSet.new([1, 2, 2, a]) |> MapSet.size() #{out}", u.([3])},
  # Strings and binaries
  {"string_interpolation", "", "", a <> ~S'"n=#{a}"', u.([42])},
  {"string_length_unicode", "", "", ~S'String.length("héllo") |> Bytes.from_u64_le()', [""]},
  {"string_functions", "", "",
   ~S'String.upcase("abc") <> String.trim("  x ") <> String.replace("a-b", "-", "+")', [""]},
  {"string_split", "", "", ~S'String.split(payload, ",") |> length() |> Bytes.from_u64_le()',
   [Base.encode16("a,b,c", case: :lower)]},
  {"string_predicates", "", "",
   ~S'if String.starts_with?(payload, "ab") and String.contains?(payload, "c"), do: "yes", else: "no"',
   [Base.encode16("abc", case: :lower), Base.encode16("xyz", case: :lower)]},
  {"string_slice", "", "", ~S'String.slice(payload, 1, 2)',
   [Base.encode16("abcd", case: :lower)]},
  {"sigil_and_charlist", "", "", ~S'length(~c"abc") + byte_size(~s(abcd)) |> Bytes.from_u64_le()',
   [""]},
  {"string_compare", "", "", ~S'if payload < "m", do: "before", else: "after"',
   [Base.encode16("abc", case: :lower), Base.encode16("xyz", case: :lower)]},
  {"inspect_to_string", "", "", a <> "inspect(a) <> to_string(a)", u.([12])},
  {"binary_part", "", "", "binary_part(payload, 1, 2)", [Base.encode16("abcd", case: :lower)]},
  {"binary_rest_match", "", "", "<<first, rest::binary>> = payload\nrest <> <<first>>",
   [Base.encode16("abcd", case: :lower)]},
  {"binary_size_from_field", "", "", "<<n::8, data::binary-size(n), _::binary>> = payload\ndata",
   [Base.encode16(<<2, ?x, ?y, ?z>>, case: :lower)]},
  {"binary_too_short", "", "", "<<x::little-unsigned-64>> = payload\nBytes.from_u64_le(x)",
   [Base.encode16("abc", case: :lower)]},
  {"bit_fields", "", "", "<<hi::4, lo::4>> = binary_part(payload, 0, 1)\n<<lo, hi>>",
   [Base.encode16(<<0x5A>>, case: :lower)]},
  {"binary_copy_big", "", "", a <> ":binary.copy(<<1>>, a) |> byte_size() |> Bytes.from_u64_le()",
   u.([10, 20_000_000])},
  {"erlang_module_call", "", "", ":erlang.byte_size(payload) |> Bytes.from_u64_le()",
   [Base.encode16("abc", case: :lower)]},
  {"base16", "", "", "Base.encode16(payload)", [Base.encode16("ab", case: :lower)]},
  {"sdk_crypto_sha256", "", "", "Crypto.sha256(payload)", [Base.encode16("abc", case: :lower)]},
  {"big_list", "", "", a <> "Enum.to_list(1..a) |> Enum.sum() #{out}", u.([100, 1_000_000])},
  {"enum_random", "", "", a <> "Enum.random([1, 2, 3, a]) #{out}", u.([4])},
  {"erlang_rand", "", "", a <> ":rand.uniform(a) #{out}", u.([100])},
  {"deep_nesting_data", "", "",
   a <>
     "[{1, [a, 2]}, {2, [3]}] |> Enum.map(fn {k, vs} -> k * Enum.sum(vs) end) |> Enum.sum() #{out}",
   u.([5])},
  {"stack_depth", "",
   "defp chain(0, h), do: h\ndefp chain(n, h), do: Crypto.blake2b_256(chain(n - 1, h) <> <<n::little-unsigned-64>>)",
   a <> "chain(a, payload)", u.([10, 1023, 1024, 50000])},
  # Variations of the constructs above: other forms, edges and inputs
  # Integers: signed values, the edges of the two ranges
  {"sub_var_then_compare", "", "", ab <> ~S'x = a - b
if x < 0, do: "neg", else: "pos"', two.([{3, 5}, {5, 3}])},
  {"sub_then_add_back", "", "", ab <> "((a - b) + b) #{out}", two.([{3, 5}])},
  {"negate_var", "", "", a <> "x = -a\nabs(x) #{out}", u.([5])},
  {"signed_compare", "", "", ab <> ~S'if 0 - a < b, do: "less", else: "not less"',
   two.([{5, 1}])},
  {"u64_max_minus_one", "", "", a <> "(a - 1) #{out}", u.([max, 10])},
  {"u64_above_i64", "", "", a <> ~S'if a > 9223372036854775807, do: "high", else: "low"',
   u.([max, 1])},
  {"literal_max_minus", "", "", a <> "(18446744073709551615 - a) #{out}", u.([0, 1])},
  {"abs_i64_min", "", "", a <> "x = 0 - a\nabs(x) #{out}", u.([9_223_372_036_854_775_808])},
  {"signed_rem", "", "", a <> "rem(0 - a, 3) #{out}", u.([7])},
  {"floor_div", "", "", a <> "Integer.floor_div(0 - a, 2) #{out}", u.([7])},
  {"bsr_negative", "", "", a <> "((0 - a) >>> 1) #{out}", u.([4])},
  {"band_negative", "", "", a <> "((0 - a) &&& 255) #{out}", u.([1])},
  {"pow_negative_base", "", "", a <> "Integer.pow(0 - a, 3) #{out}", u.([2])},
  {"negative_to_string", "", "", a <> "Integer.to_string(0 - a)", u.([5])},
  {"sum_overflow", "", "", a <> "Enum.sum([a, a]) #{out}", u.([max, 3])},
  {"mixed_add_overflow", "", "", ab <> "(a + b - b) #{out}", two.([{max, 1}])},
  {"mul_u64_edge", "", "", a <> "(a * 2) #{out}", u.([9_223_372_036_854_775_808, 3])},
  {"shift_left_overflow", "", "", a <> "(a <<< 1) #{out}", u.([9_223_372_036_854_775_808])},
  {"large_u64_div", "", "", ab <> "div(a, b) #{out}", two.([{max, 2}])},
  # Recursion
  {"tail_loop", "", "defp loop(0, acc), do: acc\ndefp loop(n, acc), do: loop(n - 1, acc + 2)",
   a <> "loop(a, 0) #{out}", u.([100, 10000, 1_000_000])},
  {"build_list", "", "defp build(0), do: []\ndefp build(n), do: [n | build(n - 1)]",
   a <> "build(a) |> length() #{out}", u.([100, 500])},
  {"recursion_100", "", "defp depth(0), do: 0\ndefp depth(n), do: 1 + depth(n - 1)",
   a <> "depth(a) #{out}", u.([100, 127, 128, 129, 1000])},
  {"tail_with_case", "", ~S'defp count_down(n, acc) do
  case n do
    0 -> acc
    _ -> count_down(n - 1, [n | acc])
  end
end', a <> "count_down(a, []) |> length() #{out}", u.([1000])},
  # Atoms
  {"atom_in_tuple", "", ~S'defp status(n) when n > 1, do: {:big, n}
defp status(n), do: {:small, n}', a <> ~S'case status(a) do
  {:big, _} -> "B"
  {:small, _} -> "S"
end', u.([1, 5])},
  {"atom_member", "", "", a <> ~S'x = if a > 1, do: :x, else: :z
if Enum.member?([:x, :y], x), do: "in", else: "out"', u.([1, 5])},
  {"atom_to_string", "", "", a <> ~S'x = if a > 1, do: :hello, else: :bye
Atom.to_string(x)', u.([1, 5])},
  {"atom_order", "", "", a <> ~S'x = if a > 1, do: :zeta, else: :alpha
if x > :beta, do: "after", else: "before"', u.([1, 5])},
  {"atom_interpolation", "", "", a <> ~S'x = if a > 1, do: :ok, else: :error
"result=#{x}"', u.([1, 5])},
  # Binaries
  {"size_16", "", "",
   "<<n::16-little, data::binary-size(n), rest::binary>> = payload\nrest <> data",
   [h.(<<2, 0, ?x, ?y, ?z>>)]},
  {"size_too_big", "", "", "<<n::8, data::binary-size(n), _::binary>> = payload\ndata",
   [h.(<<9, ?x>>)]},
  {"default_big_endian", "", "", "<<x::32, _::binary>> = payload\nBytes.from_u64_le(x)",
   [h.(<<0, 0, 1, 2, 9>>)]},
  {"signed_field", "", "", "<<x::signed-little-64>> = payload\nInteger.to_string(x)", u.([max])},
  {"build_big_endian", "", "", a <> "<<a::16-big, a::8>>", u.([258])},
  {"case_binary_head", "", "", ~S'case payload do
  <<1, rest::binary>> -> "one:" <> rest
  <<2, _::binary>> -> "two"
  _ -> "other"
end', [h.(<<1, ?a>>), h.(<<2>>), h.(<<3>>)]},
  {"binary_size_var_in_case", "", "", ~S'case payload do
  <<n, data::binary-size(n)>> -> data
  _ -> "nomatch"
end', [h.(<<2, ?a, ?b>>), h.(<<2, ?a, ?b, ?c>>)]},
  # Maps
  {"map_40_keys", "", "",
   a <>
     "m = Map.new(1..40, fn i -> {i * 7 |> rem(41), i} end)\nm |> Map.keys() |> Enum.take(3) |> Enum.sum() #{out}",
   u.([1])},
  {"map_iteration_order_binary", "", "", a <> ~S'm = %{"b" => 2, "a" => 1, "c" => a}
m |> Enum.map(fn {k, _} -> k end) |> Enum.join("")', u.([3])},
  {"map_has_key_merge", "", "",
   a <>
     "m = Map.merge(%{1 => 1}, %{2 => a})\nif Map.has_key?(m, 2), do: Map.get(m, 2) |> Bytes.from_u64_le(), else: <<>>",
   u.([9])},
  {"map_nested", "", "", a <> "m = %{x: %{y: a}}\nm.x.y #{out}", u.([4])},
  {"map_comprehension_filter", "", "",
   a <> "for({k, v} <- %{1 => 10, 2 => 20, 3 => a}, v > 15, do: k) |> Enum.sum() #{out}",
   u.([30])},
  {"map_fetch", "", "", a <> ~S'case Map.fetch(%{1 => a}, 2) do
  {:ok, v} -> Bytes.from_u64_le(v)
  :error -> "missing"
end', u.([1])},
  {"map_update_bang", "", "", a <> "Map.update!(%{k: 1}, :k, &(&1 + a)) |> Map.get(:k) #{out}",
   u.([4])},
  # Strings
  {"string_length_accent", "", "", ~S'String.length("ação") |> Bytes.from_u64_le()', [""]},
  {"string_upcase_unicode", "", "", ~S'String.upcase("ação straße")', [""]},
  {"string_reverse_combining", "", "", ~S'String.reverse("aéb")', [""]},
  {"string_split_whitespace", "", "", ~S'String.split(" a  b ") |> Enum.join("|")', [""]},
  {"string_split_empty_parts", "", "",
   ~S'String.split("a,b,,c", ",") |> length() |> Bytes.from_u64_le()', [""]},
  {"string_slice_negative", "", "", ~S'String.slice("hello", -3, 2)', [""]},
  {"string_to_integer_negative", "", "",
   ~S'String.to_integer(payload) |> abs() |> Bytes.from_u64_le()', [h.("-42"), h.("4x")]},
  {"integer_parse", "", "", ~S'case Integer.parse(payload) do
  {n, rest} -> Integer.to_string(n) <> "/" <> rest
  :error -> "error"
end', [h.("12abc"), h.("x")]},
  {"inspect_list", "", "", a <> "inspect([a, 2])", u.([1])},
  {"inspect_tuple", "", "", a <> "inspect({:ok, a})", u.([1])},
  {"inspect_binary", "", "", ~S'inspect(payload)', [h.("hi")]},
  {"string_pad", "", "", a <> ~S'String.pad_leading(Integer.to_string(a), 5, "0")', u.([42])},
  {"string_duplicate", "", "", a <> ~S'String.duplicate("ab", a)', u.([3])},
  # Enum
  {"sort_custom_fn", "", "", a <> "Enum.sort([3, a, 2], &(&1 >= &2)) |> hd() #{out}", u.([1, 9])},
  {"sort_by_stable", "", "",
   a <>
     "[{1, :a}, {0, :b}, {1, :c}] |> Enum.sort_by(&elem(&1, 0)) |> Enum.map(&elem(&1, 1)) |> Enum.map(&Atom.to_string/1) |> Enum.join()",
   u.([1])},
  {"max_empty", "", "", a <> "Enum.filter([1, 2], &(&1 > a)) |> Enum.max() #{out}", u.([0, 5])},
  {"at_negative", "", "", a <> "Enum.at([1, 2, a], -1) #{out}", u.([7])},
  {"min_max_by", "", "", a <> "{x, _} = Enum.max_by([{1, 5}, {2, a}], &elem(&1, 1))\nx #{out}",
   u.([9, 1])},
  {"dedup_scan", "", "",
   a <> "[1, 1, a, a, 2] |> Enum.dedup() |> Enum.scan(&(&1 + &2)) |> List.last() #{out}",
   u.([5])},
  {"split_with", "", "",
   a <>
     "{l, r} = Enum.split_with([1, 2, 3, a], &(rem(&1, 2) == 0))\n(length(l) * 10 + length(r)) #{out}",
   u.([4])},
  {"chunk_step_discard", "", "",
   a <> "Enum.chunk_every([1, 2, 3, a], 2, 1, :discard) |> length() #{out}", u.([4])},
  {"list_ops", "", "",
   a <>
     "[1, 2, 3] |> List.insert_at(1, a) |> List.replace_at(0, 9) |> List.delete(3) |> Enum.sum() #{out}",
   u.([5])},
  {"reduce_capture_plus", "", "", a <> "Enum.reduce(1..a, 0, &+/2) #{out}", u.([10])},
  {"slice_range", "", "", a <> "Enum.slice([1, 2, 3, a], 1..-1//1) |> Enum.sum() #{out}",
   u.([4])},
  # Functions
  {"closure_two_vars", "", "defp scaler(m, k), do: fn x -> x * m + k end",
   ab <> "f = scaler(a, b)\nEnum.map([1, 2], f) |> Enum.sum() #{out}", two.([{3, 1}])},
  {"higher_order_capture", "",
   "defp twice(x), do: x * 2\ndefp apply_all(list, f), do: Enum.map(list, f)",
   a <> "apply_all([1, a], &twice/1) |> Enum.sum() #{out}", u.([5])},
  {"then", "", "", a <> "a |> then(fn x -> x + 1 end) #{out}", u.([5])},
  {"fn_returning_fn", "", "", a <> "f = fn x -> fn y -> x + y end end\nf.(a).(1) #{out}",
   u.([5])},
  # Guards and control
  {"guard_rem", "",
   "defp parity(n) when rem(n, 2) == 0, do: \"even\"\ndefp parity(_), do: \"odd\"",
   a <> "parity(a)", u.([2, 3])},
  {"guard_byte_size", "",
   "defp kind(b) when byte_size(b) > 2, do: \"long\"\ndefp kind(_), do: \"short\"",
   "kind(payload)", [h.("abc"), h.("a")]},
  {"guard_in_range", "", "defp band(n) when n in 1..10, do: \"low\"\ndefp band(_), do: \"high\"",
   a <> "band(a)", u.([5, 50])},
  {"case_guard", "", "", a <> ~S'case a do
  n when n > 5 -> "big"
  _ -> "small"
end', u.([9, 1])},
  {"map_pattern_head", "", ~S'defp kind(%{type: :a}), do: "A"
defp kind(_), do: "other"', a <> ~S'm = if a > 1, do: %{type: :a}, else: %{type: :b}
kind(m)', u.([5, 1])},
  {"raise_message", "", "", a <> ~S'if a == 0, do: raise(ArgumentError, "zero")
"ok"', u.([0, 1])},
  {"with_else_multi", "", "",
   a <> ~S'with {:ok, x} <- (if a > 1, do: {:ok, a}, else: {:error, :small}),
     true <- x < 10 do
  "fine"
else
  {:error, :small} -> "small"
  false -> "big"
end', u.([1, 5, 50])},
  # Modules
  {"helper_chain_ordered",
   "defmodule XHelperD do\n  use JamixirSDK.Helpers\n  @k 10\n  def g(x), do: h(x) * @k\n  defp h(x), do: x + 1\nend\ndefmodule XHelperC do\n  use JamixirSDK.Helpers\n  def f(x), do: XHelperD.g(x) + 1\nend",
   "", a <> "XHelperC.f(a) #{out}", u.([2])},
  {"recursion_tail_hash_loop", "",
   "defp spin(0, h), do: h\ndefp spin(n, h), do: spin(n - 1, Crypto.blake2b_256(h))",
   a <> "spin(a, payload)", u.([10, 5000])},
  {"recursion_tail_case", "", ~S'defp count_down(n, acc) do
  case n do
    0 -> acc
    _ -> count_down(n - 1, acc + n)
  end
end', a <> "count_down(a, 0) #{out}", u.([5000, 200_000])},
  {"recursion_tail_cons", "", ~S'defp count_down(n, acc) do
  case n do
    0 -> acc
    _ -> count_down(n - 1, [n | acc])
  end
end', a <> "count_down(a, []) |> Enum.sum() #{out}", u.([10, 1000])},
  {"recursion_tail_if_with", "", ~S'defp walk(n, acc) do
  with true <- n > 0 do
    if rem(n, 2) == 0, do: walk(n - 1, acc + 2), else: walk(n - 1, acc + 1)
  else
    _ -> acc
  end
end', a <> "walk(a, 0) #{out}", u.([50000])},
  {"recursion_non_tail", "", "defp depth(0), do: 0\ndefp depth(n), do: 1 + depth(n - 1)",
   a <> "depth(a) #{out}", u.([100, 1022, 1023, 1024, 5000])},
  {"recursion_mutual", "",
   "defp ev(0), do: 1\ndefp ev(n), do: od(n - 1)\ndefp od(0), do: 0\ndefp od(n), do: ev(n - 1)",
   a <> "ev(a) #{out}", u.([10, 1022, 1023, 5000])},
  {"recursion_build_list", "", "defp build(0), do: []\ndefp build(n), do: [n | build(n - 1)]",
   a <> "build(a) |> Enum.sum() #{out}", u.([100, 1000])},
  {"recursion_cons_many", "", "", ab <> "[a, b | [1, 2]] |> Enum.sum() #{out}", two.([{3, 4}])},
  {"recursion_closure_var_map", "", "defp scaler(m, k), do: fn x -> x * m + k end",
   ab <> "f = scaler(a, b)\nEnum.map([1, 2], f) |> Enum.sum() #{out}", two.([{3, 1}])},
  {"recursion_capture_to_helper", "",
   "defp twice(x), do: x * 2\ndefp apply_all(list, f), do: Enum.map(list, f)",
   a <> "apply_all([1, a], &twice/1) |> Enum.sum() #{out}", u.([5])},
  {"recursion_fn_var_reduce", "", "",
   a <> "add = fn x, acc -> x + acc end\nEnum.reduce([1, 2, a], 0, add) #{out}", u.([5])},
  {"recursion_fn_var_filter", "", "",
   a <> "big? = fn x -> x > 2 end\nEnum.filter([1, 2, 3, a], big?) |> length() #{out}", u.([5])},
  {"recursion_then", "", "", a <> "a |> then(fn x -> x + 1 end) #{out}", u.([5])},
  # Functions added with the language guide
  {"map_put_new_take_drop", "", "",
   a <>
     "m = %{1 => a, 2 => 2, 3 => 3} |> Map.put_new(1, 9) |> Map.put_new(4, 4)\n(Map.take(m, [1, 4]) |> Map.values() |> Enum.sum()) * 100 + (Map.drop(m, [1, 4]) |> map_size()) #{out}",
   u.([7])},
  {"list_delete_at", "", "",
   a <> "[1, 2, 3, a] |> List.delete_at(-1) |> List.delete_at(9) |> Enum.sum() #{out}", u.([7])},
  {"string_case_and_edges", "", "",
   ~S'String.downcase("ÁBC") <> "|" <> String.trim_leading("  x ") <> "|" <> String.trim_trailing(" y  ") <> "|" <> (if String.ends_with?(payload, "z"), do: "z", else: "-")',
   [h.("xyz"), h.("ab")]},
  {"string_trim_nonbreaking", "", "",
   ~S'String.trim(payload) <> "|" <> Enum.join(String.split(payload), ",")',
   [h.(" a b "), h.(" \t x   y \n")]},
  {"string_graphemes_pad_trailing", "", "",
   ~S'(String.graphemes("aé") |> length() |> Integer.to_string()) <> String.pad_trailing("ab", 5, "xy")',
   [""]},
  {"integer_mod_floor_div", "", "",
   ab <> "(Integer.mod(0 - a, b) * 100 + Integer.floor_div(a, b)) |> abs() #{out}",
   two.([{7, 3}, {9, 3}])},
  {"enum_reject_while_index", "", "",
   a <>
     "l = [1, 5, 2, a, 3]\n(Enum.reject(l, &(&1 > 4)) |> length()) * 1000 + (Enum.take_while(l, &(&1 < 5)) |> length()) * 100 + (Enum.drop_while(l, &(&1 < 5)) |> length()) * 10 + Enum.find_index(l, &(&1 == a)) #{out}",
   u.([9])},
  {"enum_uniq_by_map_join", "", "",
   a <>
     ~S'Enum.uniq_by([{1, :a}, {2, :b}, {1, :c}, {a, :d}], &elem(&1, 0)) |> Enum.map_join("-", fn {n, _} -> Integer.to_string(n) end)',
   u.([2, 5])},
  {"inspect_values", "", "",
   a <>
     ~S'inspect(%{b: a, a: 1}) <> " " <> inspect([[1], [a]]) <> " " <> inspect([104, 105]) <> " " <> inspect({:ok, "x\"y"}) <> " " <> inspect(<<0, a>>) <> " " <> inspect(:"two words") <> " " <> inspect(%{"k" => nil})',
   u.([2])},
  {"inspect_escapes", "", "", ~S'inspect(payload)',
   [h.("a\nb\t\\\#{c}"), h.("é "), h.(<<255, 1>>)]},
  {"signed_fields", "", "",
   "<<x::signed-little-32, y::signed-16, _::binary>> = payload\nInteger.to_string(x) <> \",\" <> Integer.to_string(y)",
   [h.(<<255, 255, 255, 255, 128, 0, 9>>), h.(<<1, 0, 0, 0, 0, 1>>)]},
  {"map_pattern_guard", "", ~S'defp size(%{n: n}) when n > 10, do: "big"
defp size(%{n: _}), do: "small"', a <> "size(%{n: a})", u.([5, 50])},
  {"case_map_pattern", "", "", a <> ~S'case %{kind: 1, amount: a} do
  %{kind: 2} -> "refund"
  %{kind: 1, amount: n} when n > 100 -> "large"
  %{kind: 1} -> "small"
end', u.([5, 500])},
  {"mixed_map", "", "", a <> "map_size(%{kind: :pay, amount: a}) #{out}", u.([1])},
  {"comparisons_and_type_guards", "", ~S'defp kind(x) when is_list(x), do: 1
defp kind(x) when is_map(x), do: 2
defp kind(x) when is_tuple(x), do: 3
defp kind(x) when is_atom(x), do: 4
defp kind(x) when is_boolean(x), do: 5
defp kind(_), do: 6',
   a <>
     "(if a != 3 and a <= 9, do: 100, else: 0) + kind([a]) * 10 + kind(%{a => 1}) + kind({a}) + kind(:x) + kind(a > 1) #{out}",
   u.([2, 3])},
  {"exit_reason", "", "", a <> ~S'if a == 0, do: exit("stop")
payload', u.([0, 1])},
  {"enum_any_all_min_by", "", "",
   a <>
     "l = [{1, 9}, {2, a}, {3, 9}]\n{k, _} = Enum.min_by(l, &elem(&1, 1))\nk * 100 + (if Enum.any?(l, fn {_, v} -> v > 8 end), do: 10, else: 0) + (if Enum.all?(l, fn {x, _} -> x > 0 end), do: 1, else: 0) #{out}",
   u.([1, 9])},
  {"map_to_list_mapset_ops", "", "",
   a <>
     "s = MapSet.new([1, 2]) |> MapSet.put(a) |> MapSet.delete(1)\nlength(Map.to_list(%{1 => 2, 3 => a})) * 100 + length(MapSet.to_list(s)) * 10 + (if MapSet.member?(s, a), do: 1, else: 0) #{out}",
   u.([5])},
  {"bitwise_functions", "", "",
   ab <>
     "Bitwise.bor(a, b) + Bitwise.bxor(a, b) * 100 + Bitwise.bsl(a, 2) * 10000 + Bitwise.bsr(b, 1) #{out}",
   two.([{12, 10}])},
  {"strict_equality", "", "",
   ab <> ~S'if a === b and not (a !== b), do: "same", else: "different"', two.([{3, 3}, {3, 4}])},
  {"mixed_list", "", "", a <> "length([1, [a]]) #{out}", u.([1])},
  {"bitwise_xor_operator", "", "", ab <> "(a ^^^ b) #{out}", two.([{12, 10}])},
  # Transfers between accounts of a map: a map in a loop, computed keys, a tuple accumulator
  {"map_transfers_tail_loop", "",
   ~S'''
   defp run(0, balances, rejected, _seed), do: {balances, rejected}

   defp run(n, balances, rejected, seed) do
     seed = next(seed)
     from = rem(seed, 100)
     seed = next(seed)
     to = rem(seed, 100)
     seed = next(seed)
     amount = rem(seed, 500)
     have = Map.get(balances, from, 1000)

     if amount <= have do
       balances = Map.put(balances, from, have - amount)
       run(n - 1, Map.put(balances, to, Map.get(balances, to, 1000) + amount), rejected, seed)
     else
       run(n - 1, balances, rejected + 1, seed)
     end
   end

   defp next(seed), do: rem(seed * 1_103_515_245 + 12_345, 2_147_483_648)
   ''',
   a <>
     ~S'''
     {balances, rejected} = run(a, %{}, 0, 42)
     checksum = Enum.reduce(balances, 0, fn {account, balance}, acc -> acc + account * balance end)
     Bytes.from_u64_le(checksum) <> Bytes.from_u64_le(rejected)
     ''', u.([0, 50])},
  {"map_transfers_reduce_tuple", "",
   ~S'''
   defp transfer(balances, rejected, seed) do
     seed = next(seed)
     from = rem(seed, 100)
     seed = next(seed)
     to = rem(seed, 100)
     seed = next(seed)
     amount = rem(seed, 500)
     have = Map.get(balances, from, 1000)

     if amount <= have do
       balances = Map.put(balances, from, have - amount)
       {Map.put(balances, to, Map.get(balances, to, 1000) + amount), rejected, seed}
     else
       {balances, rejected + 1, seed}
     end
   end

   defp next(seed), do: rem(seed * 1_103_515_245 + 12_345, 2_147_483_648)
   ''',
   a <>
     ~S'''
     {balances, rejected, _} = Enum.reduce(1..a//1, {%{}, 0, 42}, fn _, {b, r, s} -> transfer(b, r, s) end)
     checksum = Enum.reduce(balances, 0, fn {account, balance}, acc -> acc + account * balance end)
     Bytes.from_u64_le(checksum) <> Bytes.from_u64_le(rejected)
     ''', u.([0, 50])},
  {"map_transfers_tuple_params", "",
   ~S'''
   defp transfer({from, to, amount}, {balances, rejected}) do
     have = Map.get(balances, from, 1000)

     if amount <= have do
       balances = Map.put(balances, from, have - amount)
       {Map.put(balances, to, Map.get(balances, to, 1000) + amount), rejected}
     else
       {balances, rejected + 1}
     end
   end
   ''',
   a <>
     ~S'''
     transfers = Enum.map(1..a//1, fn i -> {rem(i * 7, 100), rem(i * i * 13, 100), rem(i * i * 31, 500)} end)
     {balances, rejected} = Enum.reduce(transfers, {%{}, 0}, &transfer/2)
     checksum = Enum.reduce(balances, 0, fn {account, balance}, acc -> acc + account * balance end)
     Bytes.from_u64_le(checksum) <> Bytes.from_u64_le(rejected)
     ''', u.([0, 50])}
]
