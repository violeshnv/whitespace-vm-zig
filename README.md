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

zig build -Doptimize=ReleaseSafe run -- interpret program/count.ws count.binary
zig build -Doptimize=ReleaseSafe run -- execute count.binary
# or
zig build -Doptimize=ReleaseSafe run -- debug count.binary
```

`count.ws` is from Whitespace language's [official website](https://web.archive.org/web/20150618184706/http://compsoc.dur.ac.uk/whitespace/tutorial.php).

This will print 0 to 10 to the terminal.

```bash
m@linux:~/project/whitespace-vm-zig$ zig build -Doptimize=ReleaseSafe run -- interpret program/count.ws count.binary
m@linux:~/project/whitespace-vm-zig$ zig build -Doptimize=ReleaseSafe run -- execute count.binary
1
2
3
4
5
6
7
8
9
10
m@linux:~/project/whitespace-vm-zig$ zig build -Doptimize=ReleaseSafe run -- debug count.binary
::> ??
error(arg): failed to parse '??': error.UnmatchedUnion
type 'help' to get help
::> help
Commands for debug:
    step [<int>]
    input <string>
    show <stack|heap|flow>
::> step 1
::> show stack
----- stack top -----
0: 0x0000000000000001
---- stack bottom ---
::> show heap
----- empty heap ------
::> show flow
0  | push     | 0x0000000000000001
1  | mark     | 0x0000000000000043
2  | dup
3  | out_int
4  | push     | 0x000000000000000a
5  | out_char
6  | push     | 0x0000000000000001
7  | add
8  | dup
9  | push     | 0x000000000000000b
10 | sub
11 | jump_z   | 0x000000000000000e // 14
12 | jump     | 0x0000000000000002 // 2
13 | mark     | 0x0000000000000045
14 | discard
15 | end
16 | mark     | 0x0000000000616464
17 | add
18 | back
19 | mark     | 0x0000007772697465
20 | dup
21 | retrieve
22 | dup
23 | jump_z   | 0x000000000000001d // 29
24 | out_char
25 | push     | 0x0000000000000001
26 | add
27 | jump     | 0x0000000000000014 // 20
28 | mark     | 0x0000000000000077726974655f656e64
29 | discard
30 | discard
31 | back
32 | mark     | 0x0000000072656164
33 | dup
34 | dup
35 | in_char
36 | retrieve
37 | dup
38 | push     | 0x000000000000000a
39 | sub
40 | jump_z   | 0x000000000000002e // 46
41 | discard
42 | push     | 0x0000000000000001
43 | add
44 | jump     | 0x0000000000000021 // 33
45 | mark     | 0x726561645f656e64
46 | discard
47 | push     | 0x0000000000000001
48 | add
49 | push     | 0x0000000000000000
50 | store
51 | back
52 | mark     | 0x006e65776c696e65
53 | push     | 0x000000000000000a
54 | push     | 0x000000000000000d
55 | out_char
56 | out_char
57 | back

pc=1
::>
```
