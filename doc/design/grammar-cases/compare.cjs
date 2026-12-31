const assert = require('node:assert/strict')
const om = require('ometajs')
const ohm = require('ohm-js')

// OMetaJS 4.0.0. Compile only the fixed local grammar below.
const source = `
ometa Base {
  value = 'x' -> 'x',
  top = value:v end -> v
}
ometa Ref <: Base {
  value = 'r' -> 'ref' | ^value
}
ometa Wrap <: Base {
  value = '(' value:v ')' -> ('wrap:' + v) | ^value
}
ometa Both <: Ref {
  value = '(' value:v ')' -> ('wrap:' + v) | ^value
}
ometa RedFirst <: Ref { value = 'r' -> 'red' | ^value }
ometa RefFirst <: Ref { value = ^value | 'r' -> 'red' }
ometa ShortFirst <: Base { value = ^value | 'x' 'x' -> 'double' }
ometa LongFirst <: Base { value = 'x' 'x' -> 'double' | ^value }
`
const g = {}
Function('require','exports',om.compile(source))(require,g)
function run(grammar, input) {
  try { return grammar.matchAll(input,'top') }
  catch (e) { if (!/match|expected|failed/i.test(e.message)) throw e; return null }
}
for (const [name, input, expected] of [
  ['Base','x','x'],['Ref','r','ref'],['Wrap','(x)','wrap:x'],
  ['Ref','(r)',null],['Wrap','(r)',null],['Both','(r)','wrap:ref'],
  ['RedFirst','r','red'],['RefFirst','r','ref'],
  ['ShortFirst','xx',null],['LongFirst','xx','double']
]) {
  let actual=run(g[name],input)
  console.log('OMetaJS',name,input,actual)
  assert.equal(actual,expected)
}

// Ohm 17.5.0. The integrator instantiates each fragment on a chosen parent.
const ref = 'value += ref\n ref = "r"'
const wrap = 'value += wrap\n wrap = "(" value ")"'
const red = 'value += red\n red = "r"'
const gs=ohm.grammars(`
Base { value = "x" }
Ref <: Base { ${ref} }
Wrap <: Base { ${wrap} }
Both <: Ref { ${wrap} }
Reverse <: Wrap { ${ref} }
RedFirst <: Ref { ${red} }
Red <: Base { ${red} }
RefFirst <: Red { ${ref} }
ShortFirst <: Base { value := ... | "xx" }
LongFirst <: Base { value += "xx" }
`)
for(const [name,input,expected] of [
  ['Base','x',true],['Ref','(r)',false],['Wrap','(r)',false],
  ['Both','(r)',true],['Reverse','(r)',true],
  ['ShortFirst','xx',false],['LongFirst','xx',true]
]) {
  let actual=gs[name].match(input,'value').succeeded()
  console.log('Ohm',name,input,actual)
  assert.equal(actual,expected)
}
for(const [name,expected] of [['RedFirst','red'],['RefFirst','ref']]){
  const grammar=gs[name]
  const sem=grammar.createSemantics().addOperation('which',{
    value(child){return child.ctorName}
  })
  const actual=sem(grammar.match('r','value')).which()
  console.log('Ohm',name,'r',actual)
  assert.equal(actual,expected)
}
assert.throws(()=>ohm.grammar('Bad <: Base { value = "r" }',gs), /Duplicate/)
