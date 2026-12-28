defmodule JamixirSDK.Compiler.HostABI do
  @moduledoc false

  # GP Appendix B. Keep owned buffers alive across each unsafe call. The byte
  # offsets in fetch(0) select the network's core and authorization queue counts.
  def lower(:protocol_parameters, 0) do
    {[], :bytes,
     """
     let len = unsafe { api::fetch(core::ptr::null_mut(), 0, 0, 0, 0, 0) };
     let mut out = vec![0u8; len as usize];
     unsafe { api::fetch(out.as_mut_ptr(), 0, len, 0, 0, 0) };
     out
     """}
  end

  # The library says what goes where: priv/native/README.md
  def lower(:load_program, 3) do
    {[:bytes, :bytes, :u64], {:tuple, [:u64, :bytes]},
     """
     let mut words = [0u64; 39];
     assert_eq!(unsafe { crate::jamixir_guest::jamixir_program(a0.as_ptr(), a0.len(), a1.as_ptr(), a1.len(), words.as_mut_ptr()) }, 0, "not a program");
     let (offset, size) = (words[0] as usize, words[1]);
     let machine = unsafe { api::machine(api::compile(0, a0[offset..].as_ptr(), size, 0, u64::MAX), a2) };
     for region in words[15..].chunks(6) {
         let (page, pages) = (region[0], region[1]);
         let from = if region[5] == 1 { &a1 } else { &a0 };
         let data = &from[region[2] as usize..][..region[3] as usize];
         assert_eq!(unsafe { api::pages(machine, page, pages, 2) }, 0);
         assert_eq!(unsafe { api::poke(machine, data.as_ptr(), page * 4096, data.len() as u64) }, 0);
         if region[4] == 0 { assert_eq!(unsafe { api::pages(machine, page, pages, 3) }, 0); }
     }
     (machine, words[2..15].iter().flat_map(|r| r.to_le_bytes()).collect::<Vec<u8>>())
     """}
  end

  def lower(:compile, 1),
    do: {[:bytes], :u64, "unsafe { api::compile(0, a0.as_ptr(), a0.len() as u64, 0, u64::MAX) }"}

  def lower(:compile, 4),
    do:
      {[:u64, :bytes, :u64, :u64], :u64,
       "assert_eq!(a1.len(), 32); unsafe { api::compile(1, a1.as_ptr(), a3, a2, a0) }"}

  def lower(:machine, 2), do: {[:u64, :u64], :u64, "unsafe { api::machine(a0, a1) }"}

  def lower(:peek, 3) do
    {[:u64, :u64, :u64], {:tuple, [:u64, :bytes]},
     """
     let mut out = vec![0u8; usize::try_from(a2).unwrap()];
     let status = unsafe { api::peek(a0, out.as_mut_ptr(), a1, a2) };
     if status != 0 { out.clear(); }
     (status, out)
     """}
  end

  def lower(:poke, 3),
    do: {[:u64, :u64, :bytes], :u64, "unsafe { api::poke(a0, a2.as_ptr(), a1, a2.len() as u64) }"}

  def lower(:pages, 4),
    do: {[:u64, :u64, :u64, :u64], :u64, "unsafe { api::pages(a0, a1, a2, a3) }"}

  def lower(:invoke, 3) do
    {[:u64, :u64, :bytes], :bytes,
     """
     assert_eq!(a2.len(), 104);
     let mut result = vec![0u8; 128];
     result[16..24].copy_from_slice(&a1.to_le_bytes());
     result[24..].copy_from_slice(&a2);
     let (reason, arg) = unsafe { api::invoke(a0, result[16..].as_mut_ptr().cast()) };
     result[..8].copy_from_slice(&reason.to_le_bytes());
     if reason == 2 || reason == 3 { result[8..16].copy_from_slice(&arg.to_le_bytes()); }
     result
     """}
  end

  def lower(:expunge, 2), do: {[:u64, :u64], :u64, "unsafe { api::expunge(a0, a1) }"}

  def lower(:bless, 5) do
    {[:u64, :bytes, :u64, :u64, :bytes], :u64,
     """
     #{check_length(24, 4)}
     assert_eq!(a4.len() % 12, 0);
     unsafe { api::bless(a0, a1.as_ptr(), a2, a3, a4.as_ptr(), (a4.len()/12) as u64) }
     """}
  end

  def lower(:assign, 3) do
    {[:u64, :bytes, :u64], :u64,
     """
     #{check_length(82, 32)}
     unsafe { api::assign(a0, a1.as_ptr(), a2) }
     """}
  end

  def lower(:designate, 1),
    do:
      {[:bytes], :u64,
       "assert_eq!(a0.len() % 336, 0); unsafe { api::designate(a0.as_ptr(), (a0.len()/336) as u64) }"}

  def lower(:query, 2),
    do: {[:bytes, :u64], {:tuple, [:u64, :u64]}, query("u64::MAX", "a0", "a1")}

  def lower(:query, 3),
    do: {[:u64, :bytes, :u64], {:tuple, [:u64, :u64]}, query("a0", "a1", "a2")}

  defp query(service, hash, len) do
    """
    assert_eq!(#{hash}.len(), 32);
    let (status, slots) = unsafe { api::query(#{service}, #{hash}.as_ptr(), #{len}) };
    (status, if status == u64::MAX - 3 || status == u64::MAX - 8 { 0 } else { slots })
    """
  end

  defp check_length(offset, size) do
    """
    let mut count = [0u8; 2];
    let len = unsafe { api::fetch(count.as_mut_ptr(), #{offset}, 2, 0, 0, 0) };
    assert!(len >= #{offset + 2} && len < jam_types::LOWEST_ERROR);
    assert_eq!(a1.len(), u16::from_le_bytes(count) as usize * #{size});
    """
  end
end
