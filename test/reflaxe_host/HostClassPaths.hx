#if macro
import haxe.macro.Context;
import reflaxe.ocaml.OcamlCompiler;

/** The standalone host adds a relative compiler path beside the library's absolute paths. */
@:access(reflaxe.ocaml.OcamlCompiler)
class HostClassPaths {
	public static function check():Void {
		final compiler = new OcamlCompiler();
		function admitted(name:String):Bool {
			return switch (Context.getType(name)) {
				case TInst(owner, _): compiler.isAdmittedMonomorphicClass(owner.get());
				case _: throw 'Expected a class for $name';
			}
		}
		if (admitted("haxe.format.JsonParser"))
			throw "The target JSON parser must keep its library representation";
		if (admitted("reflaxe.ocaml.OcamlNameTools"))
			throw "A reflaxe.ocaml compiler class must keep its library representation";
		if (admitted("haxe.ds.BalancedTree"))
			throw "A Haxe standard-library class must keep its library representation";
		if (!admitted("haxe.io.Eof"))
			throw "haxe.io.Eof must keep its explicit monomorphic exception";
		if (!admitted("sample.Main"))
			throw "An application class must remain eligible for a nominal record";
		Sys.println("HOST_CLASS_PATHS:PASS");
	}
}
#end
