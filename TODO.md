Size

- Debug 17M
- ReleaseSafe 4.0M
- ReleaseFast 4.1M
- ReleaseSmall 183K

Op

- [x] new comptime assert: `invalid != any other`
- [x] make paths from group and action, groupPath() and actionPath()

Codes

- [x] get/at/lookup
- [x] invalid Integer for op without param (in storage)
- [ ] split op and arg to two ArrayList, not intended for now

Stack

- [ ] more comments
- [ ] some helper funcs
- [ ] logs
- [ ] preserveSpace remove mod div and rename moddiv to mod_div
  - [ ] is mod_div really enough?
- [ ] throw error when divmod rhs is zero
  - [x] change outLast condition to isSmall
- [x] Allocator use StackFallbackAllocator(page_allocator)

Heap

- [x] Integer difference, it's completely derived from limbs, not context needed

Flow

- [ ] compiler, not intended for now

Limbs

- [x] Tag.init, only large needs explicit init

arg

- help
- move some logic in parse to match, match returns index in args

cli

- [ ] compiler
- [ ] executer
- [ ] debugger
  - [ ] step n stack heap pc
    - may require some change in flow, EndOfProgram
  - [ ] stack heap pc
  - [ ] decompiler

All

- [ ] comment
- [ ] clean
- [ ] duty

- structured status log
- statistics for tree
- header for binary
