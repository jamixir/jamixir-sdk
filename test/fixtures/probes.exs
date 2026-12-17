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
   a <> "chain(a, payload)", u.([10, 128, 129, 2000, 50000])}
]
