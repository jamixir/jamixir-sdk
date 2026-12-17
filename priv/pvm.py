"""Small JIP-9 host for differential tests. Unknown calls fail the test."""
import ctypes as c
from copy import deepcopy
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
    "program_new": [ptr, u64, ptr], "new": [ptr, u64, ptr],
    "zero": [ptr, u64, u64], "pc_get": [ptr],
    "registers_set": [ptr, ptr], "gas_set": [ptr, u64],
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
    if name in ("gas_get", "pc_get"):
        fn.restype = u64


def check(status):
    if status:
        raise RuntimeError(f"JIP-9 error {status}")


def mem(rate, size):
    return (rate * size + 1023) // 1024


# GP Appendix B.5.2. Both the simulator port and the differential test host
# run raw programs through the public JIP-9 ABI.
WHO, HUH, OOB, FULL, CORE = MAX - 3, MAX - 8, MAX - 2, MAX - 4, MAX - 5


class Inner:
    def __init__(self):
        self.programs, self.machines = {}, {}

    def close(self):
        for vm, _ in self.machines.values():
            pvm.pvm_free(vm)
        for program in self.programs.values():
            pvm.pvm_program_free(program)

    def compile(self, code):
        used = set(self.programs) | {h for _, h in self.machines.values()}
        if len(used) >= 128:
            return FULL
        if code is None:
            return MAX
        program = ptr()
        status = pvm.pvm_program_new(code, len(code), c.byref(program))
        if status == 2:
            return HUH
        check(status)
        handle = next(i for i in range(128) if i not in used)
        self.programs[handle] = program
        return handle

    def machine(self, program, pc):
        if len(self.machines) >= 63:
            return FULL
        if program not in self.programs:
            return WHO
        vm = ptr()
        status = pvm.pvm_new(self.programs[program], pc, c.byref(vm))
        if status == 2:
            return HUH
        check(status)
        handle = next(i for i in range(63) if i not in self.machines)
        self.machines[handle] = vm, program
        return handle

    def expunge(self, mode, handle):
        if mode == 1:
            if handle not in self.programs:
                return WHO
            pvm.pvm_program_free(self.programs.pop(handle))
            return 0
        if mode != 0:
            return HUH
        if handle not in self.machines:
            return WHO
        vm, _ = self.machines.pop(handle)
        pc = pvm.pvm_pc_get(vm)
        pvm.pvm_free(vm)
        return pc

    def pages(self, handle, page, count, mode):
        if handle not in self.machines:
            return WHO
        vm, _ = self.machines[handle]
        if mode > 4 or page < 16 or page + count >= 2**20:
            return HUH
        if mode <= 2:
            check(pvm.pvm_zero(vm, page, count))
        elif pvm.pvm_check_access(vm, page * 4096, count * 4096, 1):
            return HUH
        check(pvm.pvm_set_access(vm, page, count, (0, 1, 3, 1, 3)[mode]))
        return 0

    def peek(self, handle, addr, size):
        if handle not in self.machines:
            return WHO, b""
        vm, _ = self.machines[handle]
        if addr + size > 2**32 or pvm.pvm_check_access(vm, addr, size, 1):
            return OOB, b""
        if size > 2**26:
            raise RuntimeError("guest buffer exceeds test host limit")
        buf = c.create_string_buffer(size)
        check(pvm.pvm_read(vm, addr, buf, size))
        return 0, buf.raw

    def poke(self, handle, addr, data):
        if handle not in self.machines:
            return WHO
        vm, _ = self.machines[handle]
        if addr + len(data) > 2**32 or pvm.pvm_check_access(vm, addr, len(data), 3):
            return OOB
        check(pvm.pvm_write(vm, addr, data, len(data)))
        return 0

    def invoke(self, handle, gas, data):
        if len(data) != 104:
            raise ValueError("invoke requires thirteen registers")
        if handle not in self.machines:
            return struct.pack("<QQQ", WHO, 0, gas) + data
        vm, _ = self.machines[handle]
        regs = (u64 * 13)(*struct.unpack("<13Q", data))
        reason, arg = u32(), u64()
        check(pvm.pvm_gas_set(vm, gas))
        check(pvm.pvm_registers_set(vm, regs))
        check(pvm.pvm_run(vm, c.byref(reason), c.byref(arg)))
        gas = pvm.pvm_gas_get(vm)
        pvm.pvm_registers_get(vm, regs)
        if reason.value == 4:
            check(pvm.pvm_host_return(vm, gas, regs))
        status = (0, 1, 4, 2, 3)[reason.value]
        return struct.pack("<16Q", status, arg.value if status in (2, 3) else 0, gas, *regs)


def inner_port():
    inner = Inner()
    operations = dict(compile=inner.compile, machine=inner.machine, expunge=inner.expunge,
                      pages=inner.pages, peek=inner.peek, poke=inner.poke, invoke=inner.invoke)
    try:
        for line in sys.stdin:
            op, args = json.loads(line)
            value = operations[op](*(bytes.fromhex(x) if isinstance(x, str) else x for x in args))
            if isinstance(value, tuple):
                value = [value[0], value[1].hex()]
            elif isinstance(value, bytes):
                value = value.hex()
            print(json.dumps(value), flush=True)
    finally:
        inner.close()


class Host:
    def __init__(self, vm, req):
        self.vm = vm
        self.inner = Inner()
        self.caller = req["caller"]
        self.services = req["services"]
        self.preimages = req["preimages"]
        self.requests = req["requests"]
        self.privileges = req["privileges"]
        self.queues = req["queues"]
        self.validators = req["validators"]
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
                    privileges=deepcopy(self.privileges), queues=self.queues.copy(),
                    validators=self.validators,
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
        if index == 9:
            if a == 0:
                return 1862 + mem(264, d), self.inner.compile(self.read(b, d))
            if a == 1:
                service = self.caller if f == MAX else f
                raw = self.preimages.get(str(service), {}).get(self.read(b, 32).hex())
                return 1862 + mem(366, d), self.inner.compile(
                    None if raw is None else bytes.fromhex(raw)[e:e+d])
            return 1862, HUH
        if index == 10:
            return 1862, self.inner.machine(a, b)
        if index == 11:
            status, data = self.inner.peek(a, d, e)
            if data:
                check(pvm.pvm_write(self.vm, b, data, e))
            return 377 + mem(336, e), status
        if index == 12:
            return 297 + mem(224, e), self.inner.poke(a, d, self.read(b, e))
        if index == 13:
            base, rate = {0: (212, 118), 1: (275, 121), 2: (275, 121),
                          3: (130, 29), 4: (130, 29)}.get(e, (80, 0))
            cost = base + rate * d
            return cost, self.inner.pages(a, b, d, e) if gas >= cost else 0
        if index == 14:
            data = self.read(b, 112)
            budget, = struct.unpack_from("<Q", data)
            if gas < 968 + budget:
                return 968 + budget, 0
            result = self.inner.invoke(a, budget, data[8:])
            reason, arg, left = struct.unpack_from("<3Q", result)
            if reason == WHO:
                return 968 + budget, WHO
            if reason in (2, 3):
                regs[8] = arg
            check(pvm.pvm_write(self.vm, b, result[16:], 112))
            return 968 + budget - left, reason
        if index == 15:
            return 335, self.inner.expunge(a, b)
        if index == 16:
            cost = 422 + 20 * g
            old = self.privileges
            previous = old["assigners"]
            ids = struct.unpack("<2I", self.read(b, 8))
            ids = [x if x != 2**32-1 else y for x, y in zip(ids, previous)]
            always = {str(k): v for k, v in struct.iter_unpack("<IQ", self.read(f, 12*g))}
            new = dict(manager=a, delegator=d, registrar=e, assigners=ids, always=always)
            for key in ("manager", "delegator", "registrar"):
                if new[key] == MAX:
                    new[key] = old[key]
            if len(always) != g:
                return cost, HUH
            if self.caller != old["manager"] and (
                    new["manager"] != old["manager"] or always != old["always"] or
                    any(x != y and y != self.caller for x, y in zip(ids, previous)) or
                    any(new[k] != old[k] and old[k] != self.caller for k in ("delegator", "registrar"))):
                return cost, HUH
            if any(new[k] >= 2**32 for k in ("manager", "delegator", "registrar")):
                return cost, WHO
            self.privileges = new
            return cost, 0
        if index == 17:
            if a >= 2:
                return 1818, CORE
            if self.privileges["assigners"][a] != self.caller:
                return 1818, HUH
            if d >= 2**32:
                return 1818, WHO
            self.queues[str(a)] = self.read(b, 32*80).hex()
            self.privileges["assigners"][a] = d
            return 1818, 0
        if index == 18:
            cost = 1100 + 302*b
            if b != 6 or self.privileges["delegator"] != self.caller:
                return cost, HUH
            self.validators = self.read(a, 336*b).hex()
            return cost, 0
        if index == 24:
            service = self.caller if a == MAX else a
            if d >= 2**32-2:
                return 643, HUH
            if service != self.caller and service not in self.services:
                return 643, WHO
            slots = self.requests.get(str(service), {}).get(f"{self.read(b, 32).hex()}:{d}")
            regs[8] = 0
            if slots is None:
                return 643, MAX
            x, y, z = (slots + [0, 0, 0])[:3]
            regs[8] = y + (z << 32)
            return 643, len(slots) + (x << 32)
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
        host = Host(vm, req)
        try:
            return host.execute(req["gas"])
        finally:
            host.inner.close()
    finally:
        pvm.pvm_free(vm)
        pvm.pvm_program_free(program)


if __name__ == "__main__":
    if sys.argv[1] == "--inner":
        inner_port()
    else:
        print(json.dumps(run(json.loads(sys.argv[1]))))
