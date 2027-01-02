syntax List
sorts List
start List
tokens
  Number = [0-9]+
  LAYOUT = [\ ]
rules
  List.Items = "[" {Number ","}+ "]"
  List.Optional = "(" Number? ")"
