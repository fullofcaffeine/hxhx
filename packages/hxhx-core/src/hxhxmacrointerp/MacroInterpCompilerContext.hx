package hxhxmacrointerp;

import haxe.macro.Compiler;
import haxe.macro.PlatformConfig;
import haxe.macro.Expr;
import haxe.macro.Context.Message;
import hxhxmacrointerp.MacroInterpAlloc;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpExprCodec;
import hxhxmacrointerp.MacroInterpTypeCodec.tag;

/** Standalone embeddings may omit platform details to use the eval defaults. */
typedef Configuration = {
	final version:Int;
	final args:Array<String>;
	final debug:Bool;
	final verbose:Bool;
	final foptimize:Bool;
	final platform:haxe.display.Display.Platform;
	final ?platformConfig:PlatformConfig;
	final stdPath:Array<String>;
	final mainClass:Null<TypePath>;
	final packageRules:Map<String, PackageRule>;
}

/** The eval exception paths name the standard wildcard type. Derive its
	spelling from the type constructor, without introducing a host value of that type. */
function evalPlatform():PlatformConfig {
	final wildcard:TypePath = {pack: ["StdTypes"], name: haxe.macro.Type.TDynamic(null).getName().substr(1)};
	return {
		staticTypeSystem: false,
		sys: true,
		capturePolicy: WrapRef,
		padNulls: true,
		addFinalReturn: false,
		overloadFunctions: false,
		canSkipNonNullableArgument: true,
		reservedTypePaths: [],
		supportsFunctionEquality: true,
		usesUtf16: false,
		thisBeforeSuper: true,
		supportsThreads: true,
		supportsUnicode: true,
		supportsRestArgs: false,
		supportsAtomics: false,
		exceptions: {
			nativeThrows: [],
			nativeCatches: [],
			avoidWrapping: true,
			wildcardCatch: wildcard,
			baseThrow: wildcard
		},
		scoping: {scope: BlockScope, flags: []}
	};
}

/** Project nested paths and enum arguments into fresh VM-owned containers. */
private function platformConfig(p:PlatformConfig, vm:Null<MacroTypedExprInterp>):Value {
	final writer = new MacroInterpExprWriter();
	function paths(a:Array<TypePath>):Value {
		vm?.spend(a.length);
		return arrayValue([for (item in a) writer.typePath(item)]);
	}
	final e = p.exceptions;
	vm?.spend(p.scoping.flags.length);
	final flags = [
		for (flag in p.scoping.flags)
			tag(flag, switch flag {
				case ReserveNames(names):
					vm?.spend(names.length);
					[arrayValue(names.map(s -> VString(s)))];
				default: [];
			})
	];
	return objectValue([
		"staticTypeSystem" => VBool(p.staticTypeSystem),
		"sys" => VBool(p.sys),
		"capturePolicy" => tag(p.capturePolicy, []),
		"padNulls" => VBool(p.padNulls),
		"addFinalReturn" => VBool(p.addFinalReturn),
		"overloadFunctions" => VBool(p.overloadFunctions),
		"canSkipNonNullableArgument" => VBool(p.canSkipNonNullableArgument),
		"reservedTypePaths" => paths(p.reservedTypePaths),
		"supportsFunctionEquality" => VBool(p.supportsFunctionEquality),
		"usesUtf16" => VBool(p.usesUtf16),
		"thisBeforeSuper" => VBool(p.thisBeforeSuper),
		"supportsThreads" => VBool(p.supportsThreads),
		"supportsUnicode" => VBool(p.supportsUnicode),
		"supportsRestArgs" => VBool(p.supportsRestArgs),
		"exceptions" => objectValue([
			"nativeThrows" => paths(e.nativeThrows),
			"nativeCatches" => paths(e.nativeCatches),
			"avoidWrapping" => VBool(e.avoidWrapping),
			"wildcardCatch" => writer.typePath(e.wildcardCatch),
			"baseThrow" => writer.typePath(e.baseThrow)
		]),
		"scoping" => objectValue(["scope" => tag(p.scoping.scope, []), "flags" => arrayValue(flags)]),
		"supportsAtomics" => VBool(p.supportsAtomics)
	]);
}

function configuration(c:Null<Configuration>, ?vm:MacroTypedExprInterp):Value {
	if (c == null)
		return VNull;
	final rules = new haxe.ds.StringMap<Value>();
	for (k => v in c.packageRules) {
		vm?.spend(1);
		final rule:Value = tag(v, switch v {
			case Forbidden: [];
			case Directory(path) | Remap(path): [VString(path)];
		});
		rules.set(k, rule);
	}
	vm?.spend(c.args.length);
	vm?.spend(c.stdPath.length);
	return objectValue([
		"version" => VInt(c.version),
		"debug" => VBool(c.debug),
		"verbose" => VBool(c.verbose),
		"foptimize" => VBool(c.foptimize),
		"args" => arrayValue(c.args.map(s -> VString(s))),
		"stdPath" => arrayValue(c.stdPath.map(s -> VString(s))),
		"platform" => VString(Std.string(c.platform)),
		"platformConfig" => platformConfig(c.platformConfig ?? evalPlatform(), vm),
		"mainClass" => c.mainClass == null ? VNull : new MacroInterpExprWriter().typePath(c.mainClass),
		"packageRules" => stringMapValue(rules)
	]);
}

function message(m:Message):Value {
	return switch m {
		case Info(s, p) | Warning(s, p): tag(m, [VString(s), encodePosition(p)]);
	}
}

/** Restore the previous host frame before propagating any VM control
	transfer. Deferred compiler diagnostics are reported by the outer entry. */
function scoped(invoke:() -> Value, restore:() -> Void):Value {
	final result = try invoke() catch (signal:MacroInterpControl) {
		restore();
		throw signal;
	} catch (s:String) {
		restore();
		throw s;
	} catch (e:haxe.Exception) {
		restore();
		throw e;
	}
	restore();
	return result;
}
