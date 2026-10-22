// OpenSCAD AST. Every node carries a span into its source file.

export type Span = { file: string; start: number; end: number }

export type Arg = { name: string | null; value: Expr; span: Span }
export type Param = { name: string; def: Expr | null; span: Span }

export type Expr =
  | { type: 'num'; value: number; span: Span }
  | { type: 'str'; value: string; span: Span }
  | { type: 'bool'; value: boolean; span: Span }
  | { type: 'undef'; span: Span }
  | { type: 'id'; name: string; span: Span }
  | { type: 'range'; begin: Expr; step: Expr | null; end: Expr; span: Span }
  | { type: 'vec'; items: Expr[]; span: Span }
  | { type: 'unary'; op: string; arg: Expr; span: Span }
  | { type: 'binary'; op: string; left: Expr; right: Expr; span: Span }
  | { type: 'ternary'; cond: Expr; then: Expr; else: Expr; span: Span }
  | { type: 'call'; callee: Expr; args: Arg[]; span: Span }
  | { type: 'index'; obj: Expr; index: Expr; span: Span }
  | { type: 'member'; obj: Expr; name: string; span: Span }
  | { type: 'func'; params: Param[]; body: Expr; span: Span }
  | { type: 'let'; args: Arg[]; body: Expr; span: Span }
  | { type: 'echo' | 'assert'; args: Arg[]; body: Expr | null; span: Span }
  // list-comprehension elements, only valid inside `vec`
  | { type: 'lc_for'; args: Arg[]; body: Expr; span: Span }
  | { type: 'lc_cfor'; init: Arg[]; cond: Expr; update: Arg[]; body: Expr; span: Span }
  | { type: 'lc_if'; cond: Expr; then: Expr; else: Expr | null; span: Span }
  | { type: 'lc_let'; args: Arg[]; body: Expr; span: Span }
  | { type: 'lc_each'; arg: Expr; span: Span }

export type Stmt =
  | { type: 'empty'; span: Span }
  | { type: 'assign'; name: string; value: Expr; span: Span }
  | { type: 'module_def'; name: string; params: Param[]; body: Stmt; span: Span }
  | { type: 'function_def'; name: string; params: Param[]; body: Expr; span: Span }
  | { type: 'include'; path: string; span: Span }
  | { type: 'use'; path: string; span: Span }
  | { type: 'block'; body: Stmt[]; span: Span }
  | { type: 'if'; cond: Expr; then: Stmt; else: Stmt | null; modifier: string; span: Span }
  // `head` is the call itself, without its child statement
  | { type: 'call'; name: string; args: Arg[]; child: Stmt | null; modifier: string; head: Span; span: Span }

export type Diag = { severity: 'error' | 'warning'; message: string; span: Span | null }
