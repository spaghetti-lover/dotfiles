" TLC model files (.cfg next to a .tla).
if exists("b:current_syntax")
  finish
endif

syntax keyword tlacfgSection SPECIFICATION INIT NEXT CONSTANT CONSTANTS INVARIANT INVARIANTS PROPERTY PROPERTIES
syntax keyword tlacfgSection CONSTRAINT CONSTRAINTS ACTION_CONSTRAINT ACTION_CONSTRAINTS SYMMETRY VIEW
syntax keyword tlacfgSection CHECK_DEADLOCK POSTCONDITION ALIAS
syntax keyword tlacfgBoolean TRUE FALSE
syntax keyword tlacfgWord IF THEN ELSE LET IN CASE OTHER CHOOSE DOMAIN ENABLED EXCEPT SUBSET UNCHANGED UNION
syntax match tlacfgNumber /\<\d\+\>/
syntax match tlacfgOperator +<-\|/\\\|\\/\|\\\a\+\|[=#<>~]\++
syntax region tlacfgString start=/"/ end=/"/ oneline
syntax match tlacfgComment /\\\*.*$/ contains=@Spell
syntax region tlacfgComment start=/(\*/ end=/\*)/ contains=@Spell

highlight default link tlacfgSection Keyword
highlight default link tlacfgWord Keyword
highlight default link tlacfgBoolean Boolean
highlight default link tlacfgNumber Number
highlight default link tlacfgOperator Operator
highlight default link tlacfgString String
highlight default link tlacfgComment Comment

let b:current_syntax = "tlacfg"
