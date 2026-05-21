# whitespace-vm (Zig)

A Whitespace VM written in Zig, exploring:

- pointer-free data structures (PWP style)
- inline big integer arithmetic
- memory-predictable execution

This is an experimental project focused on low-level design.

## Status

- ✅ Core VM
- ✅ CLI

# How to run

```bash
git clone https://codeberg.org/violeshnv/whitespace-vm-zig.git
cd whitespace-vm-zig

zig build -Doptimize=ReleaseSafe run -- interpret src/count.ws count.binary
zig build -Doptimize=ReleaseSafe run -- execute count.binary
# or
zig build -Doptimize=ReleaseSafe run -- debug count.binary
```

`count.ws` is from Whitespace language's [official website](https://web.archive.org/web/20150618184706/http://compsoc.dur.ac.uk/whitespace/tutorial.php).

This will print 0 to 10 to the terminal.