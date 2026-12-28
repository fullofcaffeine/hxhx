import haxe.macro.Context;
import haxe.macro.Type;
import reflaxe.ocaml.CompilationContext;
import reflaxe.ocaml.OcamlCompiler;
import reflaxe.ocaml.ast.OcamlASTPrinter;
import reflaxe.ocaml.ast.OcamlDeclarationSignature.projectDeclarationSignature;
import reflaxe.ocaml.ast.OcamlTypeExpr;
import reflaxe.ocaml.ast.OcamlExpr;
import reflaxe.ocaml.ast.OcamlRecursiveModuleCheck.checkRecursiveModule;
import reflaxe.ocaml.lowered.OcamlRepresentationRegistry;
import reflaxe.ocaml.lowered.OcamlStandardMapCarrierModel.OcamlStandardMapCarrierContract;

/** Checks exact map exports and keeps unsupported element types outside that contract. */
@:access(reflaxe.ocaml.OcamlCompiler)
class CheckSignatures {
	public static function install():Void {
		Context.onAfterTyping(_ -> {
			final representations = new OcamlRepresentationRegistry();
			final context = new CompilationContext();
			final voidType = Context.getType("Void");
			for (source in [
				"haxe.ds.StringMap<String>",
				"haxe.ds.IntMap<String>",
				"haxe.ds.ObjectMap<Key, String>",
				"Map<String, String>"
			]) {
				final present = sourceType(source);
				final nullable = sourceType("Null<" + source + ">");
				if (!OcamlStandardMapCarrierContract.nullableResultNeedsBox(nullable, present)
					|| OcamlStandardMapCarrierContract.nullableResultNeedsBox(nullable, nullable)
					|| OcamlStandardMapCarrierContract.nullableResultNeedsBox(present, present))
					throw "map result conversion lost the nullable boundary: " + source;
			}
			for (source in ["haxe.ds.IntMap<String>", "haxe.ds.StringMap<Int>", "haxe.ds.List<String>"]) {
				if (OcamlStandardMapCarrierContract.nullableResultNeedsBox(sourceType("Null<haxe.ds.StringMap<String>>"), sourceType(source)))
					throw "unrelated map result received a nullable conversion: " + source;
			}
			for (source in [
				"haxe.ds.StringMap<Dynamic>",
				"haxe.ds.IntMap<Array<Dynamic>>",
				"haxe.ds.ObjectMap<Key, Dynamic>",
				"haxe.ds.StringMap<Iterator<Int>>",
				"Map<String, Dynamic>",
				"Map<String, Map<Int, Dynamic>>",
				"Array<haxe.ds.StringMap<Dynamic>>",
				"Null<haxe.ds.StringMap<Dynamic>>",
				"Null<Map<Int, Dynamic>>",
				"haxe.ds.List<Int>"
			]) {
				final type = sourceType(source);
				if (projectDeclarationSignature([type], voidType, representations, unexpectedNominal, context) != null)
					throw "unsupported map declaration received a signature: " + source;
			}
			for (source in ["haxe.ds.StringMap<String>", "haxe.ds.IntMap<String>", "Map<String, String>"]) {
				final type = sourceType(source);
				if (projectDeclarationSignature([type], voidType, representations, _ -> TApp("HxMap.string_map", [TIdent("string")]), context) != null)
					throw "an unchecked private name authorized a map signature: " + source;
			}
			final unresolved = switch (sourceType("haxe.ds.StringMap<String>")) {
				case TInst(reference, _): TInst(reference, [Context.makeMonomorph()]);
				case _: throw "missing standard map class";
			};
			if (projectDeclarationSignature([unresolved], voidType, representations, unexpectedNominal, context) != null)
				throw "an unresolved map element received a signature";
		});
		Context.onAfterGenerate(() -> {
			check("roundtrip", "string HxMap.string_map -> string HxMap.string_map");
			check("optional", "Obj.t -> string HxMap.string_map");
			check("integers", "string HxArray.t HxMap.int_map -> string HxArray.t HxMap.int_map");
			check("objects", "(Key.t, string) HxMap.obj_map -> (Key.t, string) HxMap.obj_map");
			check("nested", "string HxMap.int_map HxMap.string_map -> string HxMap.int_map HxMap.string_map");
			check("nullable", "Obj.t -> Obj.t");
		});
	}

	static function sourceType(source:String):Type {
		return Context.typeExpr(Context.parse("(null : " + source + ")", Context.currentPos())).t;
	}

	static function unexpectedNominal(type:Type):OcamlTypeExpr {
		throw "unsupported map storage reached the nominal type mapper";
	}

	/** Checks retained declaration metadata, independently of the final native type checker. */
	static function check(name:String, expected:String):Void {
		final items = OcamlCompiler.instance.moduleChunks.itemsFor("First", "First");
		if (items == null)
			throw "missing First module";
		for (item in items)
			switch (item) {
				case ILet(bindings, _):
					for (binding in bindings)
						if (binding.name == name) {
							if (binding.signature == null)
								throw "missing map signature: " + name;
							final actual = new OcamlASTPrinter().printType(binding.signature);
							if (actual != expected)
								throw "wrong map signature: " + actual + " expected " + expected;
							switch (binding.signature) {
								case TArrow(carrier = TRuntimeApp(_, _), _): checkCell(carrier);
								case _:
							}
							return;
						}
				case IType(_, _):
			}
		throw "missing map function: " + name;
	}

	/** A map type alone cannot authorize a mismatched or effectful allocation. */
	static function checkCell(carrier:OcamlTypeExpr):Void {
		final constructor = switch (carrier) {
			case TRuntimeApp(reference, _): switch (reference.exactSymbol) {
					case "HxMap.string_map": "create_string";
					case "HxMap.int_map": "create_int";
					case "HxMap.obj_map": "create_object";
					case _: throw "unexpected map carrier";
				}
			case _: throw "missing runtime map carrier";
		};
		final create = EField(EIdent("HxMap"), constructor);
		final unit = EConst(CUnit);
		final allocation = EApp(create, [unit]);
		for (value in [
			allocation,
			EApp(EField(EIdent("Peer"), constructor), [unit]),
			EApp(EField(EIdent("HxMap"), constructor == "create_int" ? "create_string" : "create_int"), [unit]),
			EApp(create, [EApp(EIdent("Peer.run"), [unit])])
		]) {
			final cell:reflaxe.ocaml.ast.OcamlLetBinding = {
				name: "cache",
				expr: EApp(EIdent("ref"), [EAnnot(value, carrier)]),
				signature: TApp("ref", [carrier])
			};
			switch (checkRecursiveModule([ILet([cell], false)])) {
				case RecursiveModuleReady(_, false) if (value == allocation):
				case RecursiveModuleRejected(EagerInitializer("cache")) if (value != allocation):
				case _:
					throw "unsafe map initialization decision";
			}
		}
	}
}
