import ocaml.NativeHxMapDyn as Maps;
import hxhxmacrohost.MacroContextMakeExpr;

/** Exercise the checked, erased map inputs used by Context.makeExpr on OCaml. */
class HostMapReaders {
	static function main():Void {
		final strings:Map<String, String> = ["key" => "text"];
		final ints:Map<Int, Int> = [4 => 7];
		final key = {id: 1};
		final objects:Map<{id:Int}, String> = [key => "object"];
		if (!Maps.is_string_map(strings) || !Maps.is_int_map(ints) || !Maps.is_object_map(objects))
			throw "Wrong map identity";
		if (Maps.get_string_dyn(strings, Maps.keys_string_dyn(strings)[0]) != "text")
			throw "String map read";
		if (Maps.get_int_dyn(ints, Maps.keys_int_dyn(ints)[0]) != 7)
			throw "Int map read";
		if (Maps.get_object_dyn(objects, Maps.keys_object_dyn(objects)[0]) != "object")
			throw "Object map read";
		if (Maps.is_string_map(ints) || Maps.keys_int_dyn(objects).length != 0 || Maps.get_string_dyn(ints, "key") != null)
			throw "A different map family must not expose its entries";
		final pos = {file: "Map.hx", min: 0, max: 1};
		switch MacroContextMakeExpr.makeExpr(ints, pos).expr {
			case EArrayDecl([
				{expr: EBinop(OpArrow, {expr: EConst(CInt("4", _))}, {expr: EConst(CInt("7", _))})}
			]):
			case _:
				throw "Expected the map entry 4 => 7";
		}
		switch MacroContextMakeExpr.makeExpr(strings, pos).expr {
			case EArrayDecl([
				{expr: EBinop(OpArrow, {expr: EConst(CString("key", _))}, {expr: EConst(CString("text", _))})}
			]):
			case _:
				throw "Expected the string map entry key => text";
		}
		switch MacroContextMakeExpr.makeExpr(objects, pos).expr {
			case EArrayDecl([
				{expr: EBinop(OpArrow, {expr: EObjectDecl([{field: "id", expr: {expr: EConst(CInt("1", _))}}])}, {expr: EConst(CString("object", _))})}
			]):
			case _:
				throw "Expected the object map entry {id: 1} => object";
		}
		final emptyStrings = new haxe.ds.StringMap<String>();
		switch MacroContextMakeExpr.makeExpr(emptyStrings, pos).expr {
			case ENew({pack: ["haxe", "ds"], name: "StringMap"}, []):
			case _:
				throw "Expected new haxe.ds.StringMap() for empty StringMap";
		}
		switch MacroContextMakeExpr.makeExpr(42, pos).expr {
			case EConst(CInt("42", _)):
			case _:
				throw "Expected scalar Int 42";
		}
		switch MacroContextMakeExpr.makeExpr("ok", pos).expr {
			case EConst(CString("ok", _)):
			case _:
				throw "Expected scalar String ok";
		}
		Sys.println("HOST_MAP_READERS:PASS");
	}
}
