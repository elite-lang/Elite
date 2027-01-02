syntax library.variant {
use Elite
sorts Alternative Fields
tokens
  LAYOUT = [\ \t\r\n]
rules
  Fields = "(" {Param ","}* ")"
  Alternative.VariantCase = Name Fields?
  Stmt.VariantDecl = "variant" Name "{" {Alternative ","}+ "}"
  Stmt.VariantTrailing = "variant" Name "{" {Alternative ","}+ "," "}"
bind node Elite.Stmt.VariantDecl Elite.VariantDecl
bind node Elite.Stmt.VariantTrailing Elite.VariantDecl
bind node library.variant.Alternative.VariantCase Elite.VariantCase
}
