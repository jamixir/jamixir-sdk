"""Small JIP-9 host for differential tests. Unknown calls fail the test."""
import ctypes as c
import json
import os
import struct
import sys
from pathlib import Path

LIB = "_build/pvm/jamixir-pvm-0.1.0-Darwin_arm64/libjamixir_pvm.dylib"
pvm = c.CDLL(os.environ.get("JAMIXIR_PVM_LIB", LIB))
ptr, u32, u64 = c.c_void_p, c.c_uint32, c.c_uint64
MAX = 2**64 - 1
# jam_types::ProtocolParameters::tiny(), GP 0.8.1
PARAMS = struct.pack("<QQQHIIQQQQ4HI6H8I", 10, 1, 100, 2, 32, 12,
                     10_000_000, 50_000_000, 1_000_000_000, 20_000_000,
                     8, 16, 8, 3, 24, 8, 6, 80, 4, 128, 5,
                     196608, 13791360, 4000000, 3072, 49152, 128, 3072, 10)
for name, types in {
    "program_new_standard": [ptr, u64, ptr],
    "new_standard": [ptr, ptr, u64, u64, u64, ptr],
    "run": [ptr, ptr, ptr], "host_return": [ptr, u64, ptr],
    "read": [ptr, u64, ptr, u64], "write": [ptr, u64, ptr, u64],
    "set_access": [ptr, u64, u64, u32], "check_access": [ptr, u64, u64, u32],
    "registers_get": [ptr, ptr], "gas_get": [ptr], "free": [ptr], "program_free": [ptr]
}.items():
    fn = getattr(pvm, "pvm_" + name)
    fn.argtypes = types
    if name in ("free", "program_free", "registers_get"):
        fn.restype = None
    if name == "gas_get":
        fn.restype = u64


def check(status):
    if status:
        raise RuntimeError(f"JIP-9 error {status}")


def mem(rate, size):
    return (rate * size + 1023) // 1024


class Host:
    def __init__(self, vm, req):
        self.vm = vm
        self.storage = dict(req["storage"])
        self.balance = req["balance"]
        self.transfers = []
        self.yielded = ""
        self.snapshot = self.state()
        self.fetch = {int(k): bytes.fromhex(v) for k, v in req["fetch"].items()}
        self.fetch[0] = PARAMS
        self.heap = 32 + 16 * ((req["ro"] + 65535) // 65536)
        self.limit = 2**20 - 48 - 4096 - 16 * ((req["stack"] + 65535) // 65536)
        while pvm.pvm_check_access(vm, self.heap * 4096, 4096, 3) == 0:
            self.heap += 1

    def state(self):
        return dict(storage=self.storage.copy(), balance=self.balance,
                    transfers=self.transfers.copy(), yielded=self.yielded)

    def read(self, addr, size):
        if size > 2**26:
            raise RuntimeError("guest buffer exceeds test host limit")
        buf = c.create_string_buffer(size)
        check(pvm.pvm_read(self.vm, addr, buf, size))
        return buf.raw

    def copy(self, data, dst, offset, size):
        if data is None:
            return MAX
        part = data[offset:offset + size]
        if part:
            check(pvm.pvm_write(self.vm, dst, part, len(part)))
        return len(data)

    def call(self, index, regs, gas):
        a, b, d, e, f, g = regs[7:]
        if index == 0:
            return 48, gas - 48
        if index == 1:
            pages = a - self.heap if self.heap < a <= self.limit else 0
            cost = 275 + 121 * pages
            if pages and gas >= cost:
                check(pvm.pvm_set_access(self.vm, self.heap, pages, 3))
                self.heap = a
            return cost, self.heap
        if index == 2:
            base, rate = {0: (390, 0), 1: (103, 0), 2: (80, 96), 8: (84, 0),
                          9: (88, 0), 14: (287, 400)}[e]
            return base + mem(rate, d), self.copy(self.fetch[e], a, b, d)
        if index in (4, 5):
            if a != MAX:
                raise RuntimeError("foreign storage is outside this host fixture")
            key = self.read(b, d).hex()
            old = self.storage.get(key)
            if index == 4:
                cost = 2407 + mem(1736, d) + mem(248, g)
                return cost, self.copy(bytes.fromhex(old) if old else None, e, f, g)
            if f:
                self.storage[key] = self.read(e, f).hex()
            else:
                self.storage.pop(key, None)
            return 2442 + mem(3358, d) + mem(216, f), len(old) // 2 if old else MAX
        if index == 19:
            if gas >= 103:
                self.snapshot = self.state()
            return 103, gas - 103
        if index == 22:
            if a != MAX or d != 0 or not g or self.balance < e:
                raise RuntimeError("unsupported transfer in test host")
            self.transfers.append([b, e, f, self.read(g, 128).hex()])
            self.balance -= e
            return 575 + f, 0
        if index == 27:
            self.yielded = self.read(a, 32).hex()
            return 98, 0
        raise RuntimeError(f"unhandled host call {index}")

    def execute(self, budget):
        reason, arg, regs = u32(), u64(), (u64 * 13)()
        while True:
            check(pvm.pvm_run(self.vm, c.byref(reason), c.byref(arg)))
            gas = pvm.pvm_gas_get(self.vm)
            pvm.pvm_registers_get(self.vm, regs)
            if reason.value != 4:
                outcome = ["halt", "panic", "out_of_gas", "fault"][reason.value]
                break
            cost, value = self.call(arg.value, regs, gas)
            if gas < cost:
                outcome, gas = "out_of_gas", 0
                break
            regs[7] = value
            check(pvm.pvm_host_return(self.vm, gas - cost, regs))
        output = self.read(regs[7], regs[8]).hex() if outcome == "halt" else ""
        state = self.state() if outcome == "halt" else self.snapshot
        return dict(state, output=output, outcome=outcome, gas=budget - gas)


def run(req):
    blob = Path(req["path"]).read_bytes()
    args = bytes.fromhex(req["args"])
    program, vm = ptr(), ptr()
    try:
        check(pvm.pvm_program_new_standard(blob, len(blob), c.byref(program)))
        check(pvm.pvm_new_standard(program, args, len(args), req["pc"], req["gas"], c.byref(vm)))
        return Host(vm, req).execute(req["gas"])
    finally:
        pvm.pvm_free(vm)
        pvm.pvm_program_free(program)


if __name__ == "__main__":
    print(json.dumps(run(json.loads(sys.argv[1]))))
