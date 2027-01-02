@comptime func Field(T: Type, key: String, expected: Type) -> Bool {
    return hasField(T, key, expected);
}
@comptime func Is(T: Type, expected: Type) -> Bool {return sameType(T, expected);}
@comptime func HasValue(T: Type) -> Bool {return hasField(T, "value", Int);}
@private @comptime func Local(T: Type) -> Bool {return true;}
@comptime func Word(family:Int, bits:Int, name:String)->Bool{return family<2 && bits==32;}
func NamedBox(f:Int,b:Int,n:String)->Bool{return f==3 && n=="Box";}
func Wrong(f:Int,b:Int,n:String)->Int{return b;}
