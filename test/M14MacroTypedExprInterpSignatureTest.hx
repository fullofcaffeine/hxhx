import haxe.ds.Option;
import haxe.macro.Expr;
import hxhxmacrointerp.MacroInterpAlloc;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpTypeCodec.tag;
import hxhxmacrointerp.MacroTypedExprInterp;
#if macro
import haxe.macro.Context;
#else
import M14MacroTypedExprInterpApisTest as Api;
import M14MacroTypedExprInterpBridgeTest.check;
import M14MacroTypedExprInterpBridgeTest.rejects;
#end

/** Get expected digests directly from the compiler. Serializer.run has
	different null runs and enum reference numbers, even on eval. */
@:access(M14MacroTypedExprInterpApisTest)
class M14MacroTypedExprInterpSignatureTest {
	static macro function oracle():Expr {
		final shared = [1];
		final some = Some(shared);
		final mixed:Array<haxe.extern.EitherType<Option<Array<Int>>, Array<Int>>> = [some, shared];
		final ref = switch Context.getType("String") {
			case TInst(r, _): r;
			default: throw "missing class";
		}
		final objects = new haxe.ds.ObjectMap<{x:Int}, Int>();
		final enums = new haxe.ds.EnumValueMap<Binop, Int>();
		final options = new haxe.ds.EnumValueMap<Option<Int>, String>();
		for (n in [3, 1, 2, 4, 5, 6])
			options.set(Some(n), Std.string(n));
		final emptyObjects = Context.signature(objects);
		final emptyEnums = Context.signature(enums);
		objects.set({x: 1}, 2);
		enums.set(OpAdd, 2);
		final objectPair = Context.signature([objects, objects]);
		final enumPair = Context.signature([enums, enums]);
		objects.set({x: 3}, 4);
		enums.set(OpSub, 4);
		return macro {
			single: $v{Context.signature([null])},
			middle: $v{Context.signature([1, null, 2])},
			runs: $v{Context.signature([null, null, 2, null])},
			mixed: $v{Context.signature(mixed)},
			constants: $v{Context.signature([OpAdd, OpAdd])},
			repeat: $v{Context.signature([some, some])},
			distinct: $v{Context.signature([Some(shared), Some(shared)])},
			refs: $v{Context.signature([ref, ref])},
			options: $v{Context.signature(options)},
			emptyObjects: $v{emptyObjects},
			emptyEnums: $v{emptyEnums},
			objectPair: $v{objectPair},
			enumPair: $v{enumPair},
			objects: $v{Context.signature(objects)},
			enums: $v{Context.signature(enums)}
		};
	}

	#if !macro
	public static function run(vm:MacroTypedExprInterp) {
		final expected = oracle();
		function compare(value:Value, digest:String) {
			final actual = Api.invoke(vm, "Context", "signature", [value]);
			check(actual.equals(VString(digest)), 'signature expected $digest got $actual');
		}
		compare(arrayValue([VNull]), expected.single);
		compare(arrayValue([VInt(1), VNull, VInt(2)]), expected.middle);
		compare(arrayValue([VNull, VNull, VInt(2), VNull]), expected.runs);
		final shared = arrayValue([VInt(1)]);
		function some()
			return tag(Some([1]), [shared]);
		final instance = some();
		compare(arrayValue([instance, shared]), expected.mixed);
		compare(arrayValue([tag(OpAdd, []), tag(OpAdd, [])]), expected.constants);
		compare(arrayValue([instance, instance]), expected.repeat);
		compare(arrayValue([some(), some()]), expected.distinct);
		final args = [shared];
		compare(arrayValue([tag(Some([1]), args), tag(Some([1]), args)]), expected.distinct);
		final ref:haxe.macro.Type.Ref<Value> = {get: () -> throw "forced ref", toString: () -> "String"};
		compare(arrayValue([VRef(ref), VRef(ref)]), expected.refs);
		final objects = new hxhxmacrointerp.MacroInterpKeyMap(ObjectKeys);
		final enums = new hxhxmacrointerp.MacroInterpKeyMap(EnumKeys);
		final options = new hxhxmacrointerp.MacroInterpKeyMap(EnumKeys);
		for (n in [3, 1, 2, 4, 5, 6])
			options.call(vm, "set", [tag(Some(n), [VInt(n)]), VString(Std.string(n))]);
		compare(VKeyMap(options), expected.options);
		compare(VKeyMap(objects), expected.emptyObjects);
		compare(VKeyMap(enums), expected.emptyEnums);
		objects.call(vm, "set", [objectValue(["x" => VInt(1)]), VInt(2)]);
		enums.call(vm, "set", [tag(OpAdd, []), VInt(2)]);
		compare(arrayValue([VKeyMap(objects), VKeyMap(objects)]), expected.objectPair);
		compare(arrayValue([VKeyMap(enums), VKeyMap(enums)]), expected.enumPair);
		objects.call(vm, "set", [objectValue(["x" => VInt(3)]), VInt(4)]);
		enums.call(vm, "set", [tag(OpSub, []), VInt(4)]);
		compare(VKeyMap(objects), expected.objects);
		compare(VKeyMap(enums), expected.enums);
		objects.call(vm, "set", [objectValue(new haxe.ds.StringMap()), VKeyMap(objects)]);
		rejects(() -> Api.invoke(vm, "Context", "signature", [VKeyMap(objects)]));
	}
	#end
}
