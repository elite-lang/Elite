syntax Elite {
start Program
sorts StaticElse DomainExclusion WhereGuard DomainUnion DomainIntersection DomainAtom WhereParam ContractClause WhereRule ValueBody ValuePrefix PlusToken MinusToken Program Stmt Expr Scoped MacroName TemplateName ScalarArg TypeArg Fragment Prefix Name OperatorName Type Init Annotation Param Body Otherwise Arg Modifier PackagePath ImportKeyword LetKeyword ElseKeyword AndToken MultiplyToken NewKeyword AllocType DeleteKeyword ReturnKeyword DeferKeyword ConstKeyword Arm BlockArm EnumItem UnionBody UnionField UnionFieldBare
tokens
  LAYOUT = [\ \t\r\n]
  LAYOUT = "//" [\ -~]* "\n"
  LAYOUT = "//" [\ -~]* "\r\n"
  ID = [a-zA-Z_] [a-zA-Z_0-9]*
  ID = "return" {reject}
  ID = "if" {reject}
  ID = "else" {reject}
  ID = "while" {reject}
  ID = "for" {reject}
  ID = "do" {reject}
  ID = "until" {reject}
  ID = "break" {reject}
  ID = "continue" {reject}
  ID = "const" {reject}
  ID = "let" {reject}
  OP = [!%&*+\-/<=>?@^|~] [!%&*+\-/<=>?@^|~]*
  ID = "operator" {reject}
  ID = "func" {reject}
  ID = "enum" {reject}
  ID = "match" {reject}
  ID = "union" {reject}
  ID = "struct" {reject}
  ID = "namespace" {reject}
  ID = "import" {reject}
  ID = "defer" {reject}
  ID = "new" {reject}
  ID = "delete" {reject}
  ID = "null" {reject}
  ID = "true" {reject}
  ID = "false" {reject}
  ID = "macro" {reject}
  ID = "quote" {reject}
  PATH = ID
  PATH = ID "." PATH
  INT = [0-9]+
  FLOAT = [0-9]+ "." [0-9]+
  TEXTCHAR = [\t\x20-\x21\x23-\x5b\x5d-\x7e\x80-\xff]
  TEXTCHAR = "\\" [\\\"nrt]
  TEXT = "\"" TEXTCHAR* "\""
restrictions
  PlusToken -/- [+]
  MinusToken -/- [-]
  AndToken -/- [&]
  MultiplyToken -/- [*]
  ID -/- [a-zA-Z_0-9]
  INT -/- [0-9]
  PATH -/- [a-zA-Z_0-9.]
  ImportKeyword -/- [a-zA-Z_0-9]
  ConstKeyword -/- [a-zA-Z_0-9]
  DeferKeyword -/- [a-zA-Z_0-9]
  ReturnKeyword -/- [a-zA-Z_0-9]
  NewKeyword -/- [a-zA-Z_0-9]
  DeleteKeyword -/- [a-zA-Z_0-9]
  ElseKeyword -/- [a-zA-Z_0-9]
  LetKeyword -/- [a-zA-Z_0-9]
rules
  Program.Program = Stmt*
  Name.Identifier = ID
  MacroName.Identifier = PATH
  OperatorName.Identifier = "operator" OP
  Expr = OperatorName
  Expr.OperatorMember = Expr "." OperatorName {group Call}
  Stmt.OperatorDecl = Modifier* OperatorName "(" {Param ","}* ")" "->" Type Body
  Expr = Name
  Expr.IntLiteral = INT
  ScalarArg.FloatLiteral = FLOAT
  Expr.NullLiteral = "null"
  Expr = ScalarArg
  ScalarArg.ListNode = "[" {Expr ","}+ "]"
  Expr.EmptyList = "[" "]" {group EmptyList}
  Expr.MemberExpr = Expr "." Name {group Call}
  Expr.SliceExpr = Expr "[" Expr? ":" Expr? "]" {group Call}
  Expr.IndexExpr = Expr "[" {Expr ","}+ "]" {group Call}
  NewKeyword = "new"
  AllocType.NamedType = PATH
  Expr.NewExpr = NewKeyword AllocType "(" {Arg ","}* ")"
  Expr.NewArray = NewKeyword AllocType "[" {Expr ","}+ "]" {group Allocation}
  Expr.NewRows = NewKeyword AllocType "[" Expr "]" "[" Expr "]" {group Allocation}
  Expr.CallExpr = Expr "(" {Arg ","}* ")" {group Call}
  Arg = Expr
  Arg.NamedArg = ID ":" Expr
  Expr.MacroCall = "@" MacroName "(" {Expr ","}* ")" Body?
  Expr.LambdaExpr = "(" {Param ","}* ")" "=>" Expr {group Lambda, right}
  Expr.QuoteExpr = "quote" "{" Fragment "}"
  Fragment = Expr
  Fragment.BlockExpr = Prefix Expr
  Prefix.Block = Stmt+
  Fragment.Block = Stmt*
  Expr.SpliceExpr = "$" "(" Expr ")"
  Type.NamedType = PATH
  TypeArg = Type
  TypeArg.NamedType = INT
  TypeArg.ValueArgument = ScalarArg
  ScalarArg = "(" Expr ")" {bracket}
  ScalarArg.StringLiteral = TEXT
  ScalarArg.True = "true"
  ScalarArg.False = "false"
  Type.ApplyType = PATH "(" {TypeArg ","}* ")"
  Type.PointerType = "*" Type
  Type.ConstType = ConstKeyword Type
  Type.RectArrayType = "[" Type ";" Expr "," {Expr ","}+ "]"
  Type.ConstraintList = "Constraint" "[" "]"
  Type.ArrayType = "[" Type ";" Expr? "]"
  Annotation = ":" Type
  Init = "=" Expr
  Scoped.VarDecl = LetKeyword Name Annotation? Init? ";"
  Stmt.DirectInit = Type Name "(" {Expr ","}* ")" ";"
  Param.Parameter = Modifier* Name ":" Type Init?
  Stmt.AnnotationDecl = "annotation" "@" Name "=" Name "(" Name ")" ";"
  Stmt.LifecycleDecl = "lifecycle" "@" Name "=" Name "(" Name "," INT ")" ";"
  Modifier = "@" Name
  Modifier.Intrinsic = "@" "intrinsic" "(" TEXT ")"
  Modifier.Assembly = "@" "asm" "(" TEXT ")"
  WhereGuard.ValueArgument = "&&" Expr
  WhereRule.Guarded = "in" DomainUnion WhereGuard
  WhereRule.Domain = "in" DomainUnion
  DomainUnion = DomainIntersection
  DomainUnion.SetUnion = DomainUnion "|" DomainIntersection
  DomainIntersection = DomainAtom
  DomainIntersection.SetIntersection = DomainIntersection "&" DomainAtom
  DomainIntersection.SetDifference = DomainIntersection DomainExclusion
  DomainExclusion.Exclude = "-" DomainAtom
  DomainAtom = Type
  DomainAtom.SetComplement = "~" DomainAtom
  DomainAtom = "(" DomainUnion ")" {bracket}
  WhereParam.LessEqual = Name "<=" Name
  WhereParam.EqualSize = Name "." "size" "==" Name "." "size"
  ContractClause.LessEqual = "requires" Name "<=" Name
  ContractClause.Disjoint = "requires" "disjoint" "(" Name "," Name ")"
  ContractClause.EqualSize = "requires" Name "." "size" "==" Name "." "size"
  ContractClause.Initialized = "ensures" "initialized" "(" Name "[" "0" ":" "result" "]" ")"
  ContractClause.ResultBound = "ensures" "result" "<=" Name
  Stmt.ContractFunction = Modifier* "func" Name "(" {Param ","}* ")" "->" Type ContractClause+ Body
  WhereParam.Disjoint = "disjoint" "(" Name "," Name ")"
  WhereParam.TypeBinding = Name WhereRule
  Stmt.WhereFunction = Modifier* "func" Name "(" {Param ","}* ")" "->" Type "where" {WhereParam ","}+ Body
  Stmt.FunctionDecl = Modifier* "func" Name "(" {Param ","}* ")" "->" Type Body
  Stmt.VariadicFunction = Modifier* "func" Name "(" {Param ","}+ "," "..." ")" "->" Type ";"
  Stmt.ExternalFunction = Modifier* "func" Name "(" {Param ","}* ")" "->" Type ";"
  EnumItem.EnumCase = Name Init?
  Stmt.UnionDecl = "union" Name UnionBody
  UnionBody.Block = "{" UnionField+ "}"
  UnionField = LetKeyword UnionFieldBare
  UnionField = UnionFieldBare
  UnionFieldBare.VarDecl = Name ":" Type ";"
  Scoped.EnumDecl = "enum" Name Annotation? "{" {EnumItem ","}+ "}"
  Scoped.EnumDeclTrailing = "enum" Name Annotation? "{" {EnumItem ","}+ "," "}"
  Expr.MatchExpr = "match" Expr "{" {Arm ","}+ "}"
  Expr.MatchExprTrailing = "match" Expr "{" {Arm ","}+ "," "}"
  Arm.MatchArm = Expr "=>" Expr
  Stmt.MatchStmt = "match" Expr "{" {BlockArm ","}+ "}"
  Stmt.MatchStmtTrailing = "match" Expr "{" {BlockArm ","}+ "," "}"
  BlockArm.MatchStmtArm = Expr "=>" Body
  TemplateName.Identifier = PATH
  Stmt.GenericStructDecl = "struct" Name "(" {Param ","}+ ")" Body
  Stmt.TemplateDecl = "template" Name "(" {Param ","}+ ")" Body
  Stmt.RecordSpecialization = "specialize" Name "=" TemplateName "(" {TypeArg ","}+ ")" ";"
  Stmt = Scoped
  Stmt.VisibleDecl = Modifier Scoped
  Scoped.NamespaceDecl = "namespace" Name? Body
  Scoped.StructDecl = "struct" Name Body
  ConstKeyword = "const"
  Scoped.ConstDecl = ConstKeyword Name Annotation? "=" Expr ";"
  DeferKeyword = "defer"
  ReturnKeyword = "return"
  DeleteKeyword = "delete"
  ElseKeyword = "else"
  LetKeyword = "let"
  ImportKeyword = "import"
  Stmt.ImportDecl = ImportKeyword PackagePath ";"
  Stmt.ImportBare = ImportKeyword PATH
  PackagePath = "\"" PATH "\""
  PackagePath = PATH
  Scoped.MacroDecl = "macro" Name "(" {Name ","}* ")" Body
  Body.Block = "{" Stmt* "}"
  Stmt = Body
  Stmt.ExprStmt = Expr ";"
  Stmt.ReturnStmt = ReturnKeyword Expr? ";"
  Stmt.BreakStmt = "break" ";"
  Stmt.ContinueStmt = "continue" ";"
  Stmt.DeferStmt = DeferKeyword Stmt
  Stmt.DeleteStmt = DeleteKeyword Expr ";"
  Stmt.DeleteArrayStmt = DeleteKeyword "[" "]" Expr ";"
  Stmt.ComptimeIf = "@" "comptime" "if" "(" Expr ")" Body StaticElse?
  StaticElse = ElseKeyword Body
  Stmt.ComptimeMatch = "@" "comptime" "match" Expr "{" {BlockArm ","}+ "}"
  Stmt.ComptimeMatchTrailing = "@" "comptime" "match" Expr "{" {BlockArm ","}+ "," "}"
  Stmt.IfStmt = "if" "(" Expr ")" Body Otherwise?
  Otherwise = ElseKeyword Stmt
  Stmt.WhileStmt = "while" "(" Expr ")" Body
  Stmt.DoWhileStmt = "do" Body "while" "(" Expr ")" ";"
  Stmt.DoUntilStmt = "do" Body "until" "(" Expr ")" ";"
  Stmt.ComptimeFor = "@" "comptime" "for" "(" Name "in" Expr ")" Body
  Stmt.ForEachStmt = "for" "(" Name "in" Expr ")" Body
  Stmt.ForStmt = "for" "(" Stmt Expr ";" Expr ")" Body
  ValuePrefix.Block = Stmt*
  ValueBody.BlockExpr = "{" ValuePrefix Expr "}"
  Expr = ValueBody
  Expr.EffectExpr = Body
  Expr.IfExpr = "if" "(" Expr ")" ValueBody ElseKeyword ValueBody
  PlusToken = "+"
  MinusToken = "-"
  Expr.PreIncrement = "++" Expr {group Unary}
  Expr.PreDecrement = "--" Expr {group Unary}
  Expr.Increment = Expr "++" {group Post}
  Expr.Decrement = Expr "--" {group Post}
  Expr.Address = "&" Expr {group Unary}
  Expr.Deref = "*" Expr {group Unary}
  ScalarArg.Negate = MinusToken Expr {group Unary}
  ScalarArg.Positive = PlusToken Expr {group Unary}
  ScalarArg.Not = "!" Expr {group Unary}
  ScalarArg.Complement = "~" Expr {group Unary}
  MultiplyToken = "*"
  ScalarArg.Multiply = Expr MultiplyToken Expr {group Product, left}
  ScalarArg.Divide = Expr "/" Expr {group Product, left}
  ScalarArg.Remainder = Expr "%" Expr {group Product, left}
  ScalarArg.Add = Expr PlusToken Expr {group Sum, left}
  ScalarArg.Subtract = Expr MinusToken Expr {group Sum, left}
  ScalarArg.ShiftLeft = Expr "<<" Expr {group Shift, left}
  ScalarArg.ShiftRight = Expr ">>" Expr {group Shift, left}
  ScalarArg.Less = Expr "<" Expr {group Compare, non-assoc}
  ScalarArg.LessEqual = Expr "<=" Expr {group Compare, non-assoc}
  ScalarArg.Greater = Expr ">" Expr {group Compare, non-assoc}
  ScalarArg.GreaterEqual = Expr ">=" Expr {group Compare, non-assoc}
  ScalarArg.Equal = Expr "==" Expr {group Equality, non-assoc}
  ScalarArg.Different = Expr "!=" Expr {group Equality, non-assoc}
  AndToken = "&"
  ScalarArg.BitAnd = Expr AndToken Expr {group BitAnd, left}
  ScalarArg.BitXor = Expr "^" Expr {group BitXor, left}
  ScalarArg.BitOr = Expr "|" Expr {group BitOr, left}
  ScalarArg.And = Expr "&&" Expr {group And, left}
  ScalarArg.Or = Expr "||" Expr {group Or, left}
  Expr.Assign = Expr "=" Expr {group Assign, right}
  Expr.AddAssign = Expr "+=" Expr {group Assign, right}
  Expr.SubAssign = Expr "-=" Expr {group Assign, right}
  Expr.MulAssign = Expr "*=" Expr {group Assign, right}
  Expr.DivAssign = Expr "/=" Expr {group Assign, right}
  Expr.AndAssign = Expr "&=" Expr {group Assign, right}
  Expr.OrAssign = Expr "|=" Expr {group Assign, right}
  Expr.XorAssign = Expr "^=" Expr {group Assign, right}
  Expr.ShiftLeftAssign = Expr "<<=" Expr {group Assign, right}
  Expr.ShiftRightAssign = Expr ">>=" Expr {group Assign, right}
  Expr.ModAssign = Expr "%=" Expr {group Assign, right}
priorities
  Call > EmptyList
  Call > Allocation
  Call > Post > Power > Unary > Product > Sum > Shift > Compare > Equality > BitAnd > BitXor > BitOr > And > Or > Assign > Lambda
}
