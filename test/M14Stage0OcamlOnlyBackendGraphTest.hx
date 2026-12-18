#if !macro
import backend.BackendAbi;
import backend.BackendRegistrationSpec;
import backend.BackendRegistry;
import backend.ITargetBackendProvider;
import backend.TargetCoreBackend;
import hxhx.BackendProviderResolver;
import hxhx.Stage3BackendPluginSupport;
#end

/**
	Verifies that `-D hxhx_stage0_ocaml_only` keeps OCaml backends intact while
	excluding all non-OCaml builtin Stage3 backends from both `BackendRegistry`
	and the `hxhx.Main` Stage0 compile graph.
**/
class M14Stage0OcamlOnlyBackendGraphTest {
	#if macro
	static function fullTypeName(type:haxe.macro.Type):Null<String> {
		final base:Null<haxe.macro.Type.BaseType> = switch (type) {
			case TInst(ref, _): ref.get();
			case TEnum(ref, _): ref.get();
			case TAbstract(ref, _): ref.get();
			case TType(ref, _): ref.get();
			case _: null;
		};
		if (base == null)
			return null;
		return base.pack.length == 0 ? base.name : base.pack.join(".") + "." + base.name;
	}

	public static function assertOcamlOnlyMainGraph():Void {
		haxe.macro.Compiler.define("target.threaded", "1");
		haxe.macro.Compiler.define("sys", "1");
		haxe.macro.Context.onGenerate(function(types:Array<haxe.macro.Type>):Void {
			final forbiddenPrefixes = ["backend.cpp.", "backend.source.", "backend.vm.", "backend.js."];
			final forbiddenFound = new Array<String>();
			final required = [
				"backend.BackendRegistry" => false,
				"backend.ocaml.OcamlStage3Backend" => false,
				"backend.ocaml.OcamlNativeBackend" => false,
				"hxhx.Stage3BackendPluginSupport" => false
			];
			for (type in types) {
				final fullName = fullTypeName(type);
				if (fullName == null)
					continue;
				if (required.exists(fullName))
					required.set(fullName, true);
				for (prefix in forbiddenPrefixes) {
					if (StringTools.startsWith(fullName, prefix)) {
						forbiddenFound.push(fullName);
						break;
					}
				}
			}
			if (forbiddenFound.length > 0) {
				forbiddenFound.sort(Reflect.compare);
				haxe.macro.Context.error('hxhx_stage0_ocaml_only leaked non-OCaml backend types into hxhx.Main: ${forbiddenFound.slice(0, 12).join(", ")} (total=${forbiddenFound.length})',
					haxe.macro.Context.currentPos());
			}
			for (name => seen in required) {
				if (!seen)
					haxe.macro.Context.error('hxhx_stage0_ocaml_only missing expected OCaml graph type: $name', haxe.macro.Context.currentPos());
			}
		});
	}
	#else
	#if !hxhx_stage0_ocaml_only
	#error "M14Stage0OcamlOnlyBackendGraphTest must be compiled with -D hxhx_stage0_ocaml_only"
	#end
	static function assertTrue(condition:Bool, message:String):Void {
		if (!condition)
			throw message;
	}

	static function assertFailsContains(fn:Void->Void, expected:String):Void {
		var message = "";
		try {
			fn();
		} catch (error:haxe.Exception) {
			message = error.message;
		}
		assertTrue(message.length > 0, "expected failing call containing: " + expected);
		assertTrue(message.indexOf(expected) >= 0, "error mismatch (" + expected + "): " + message);
	}

	static function haxeBinary():String {
		final configured = Sys.getEnv("HAXE_BIN");
		if (configured != null && configured != "")
			return configured;
		return sys.FileSystem.exists("node_modules/.bin/haxe") ? "node_modules/.bin/haxe" : "haxe";
	}

	static function assertOcamlOnlyMainTypecheck():Void {
		final args = ("-cp test -cp packages/hxhx/src -cp packages/hxhx-core/src"
			+ " -cp packages/reflaxe.ocaml/src -cp packages/reflaxe.ocaml/std -cp packages/reflaxe.ocaml/std/ocaml/_std"
			+ " -D reflaxe -D reflaxe_ocaml -D ocaml -D hxhx -D hxhx_stage0_ocaml_only -D no-traces -D no_traces"
			+ " --macro M14Stage0OcamlOnlyBackendGraphTest.assertOcamlOnlyMainGraph() -main hxhx.Main --no-output").split(" ");
		final process = new sys.io.Process(haxeBinary(), args);
		final output = process.stdout.readAll().toString() + process.stderr.readAll().toString();
		final status = process.exitCode();
		process.close();
		assertTrue(status == 0, 'hxhx.Main --no-output typecheck under -D hxhx_stage0_ocaml_only failed (exit=$status):\n$output');
	}

	static function main():Void {
		BackendRegistry.clearDynamicRegistrations();
		final ids = BackendRegistry.supportedTargetIds();
		#if reflaxe_ocaml
		assertTrue(ids.length == 2 && ids.indexOf("ocaml-native") >= 0, "unexpected targets: " + ids.join(", "));
		final ocamlNative = BackendRegistry.descriptorForTarget("ocaml-native");
		assertTrue(ocamlNative != null && ocamlNative.implId == "builtin/reflaxe-ocaml", "unexpected ocaml-native descriptor");
		#else
		assertTrue(ids.length == 1, "expected only ocaml-stage3 under -D hxhx_stage0_ocaml_only, got: " + ids.join(", "));
		#end
		assertTrue(ids.indexOf("ocaml-stage3") >= 0, "missing ocaml-stage3 under -D hxhx_stage0_ocaml_only");
		final ocamlStage3 = BackendRegistry.descriptorForTarget("ocaml-stage3");
		assertTrue(ocamlStage3 != null && ocamlStage3.implId == "builtin/ocaml-stage3", "unexpected ocaml-stage3 descriptor");

		for (target in [
			"js-native",
			"cpp-native",
			"neko-native",
			"hl-native",
			"python-native",
			"java-native",
			"cs-native",
			"php-native",
			"lua-native"
		]) {
			assertTrue(ids.indexOf(target) == -1, "unexpected builtin target: " + target);
			assertTrue(BackendRegistry.descriptorForTarget(target) == null, "expected null descriptor: " + target);
			assertTrue(BackendRegistry.createForTarget(target) == null, "expected null backend: " + target);
			assertFailsContains(function() BackendRegistry.requireForTarget(target), "unknown Stage3 backend: " + target);
			assertFailsContains(function() BackendRegistry.requireForTarget(target), "ocaml-stage3");
		}

		final selection = Stage3BackendPluginSupport.selectBackend("ocaml-stage3", []);
		assertTrue(selection.descriptor.implId == "builtin/ocaml-stage3", "unexpected selectBackend(ocaml-stage3) implId");
		assertTrue(selection.retainNativeCall != null, "ocaml-stage3 should retain its Stage3 OCaml native call policy");
		assertFailsContains(function() Stage3BackendPluginSupport.selectBackend("cpp-native", []), "unknown Stage3 backend: cpp-native");
		assertFailsContains(function() BackendProviderResolver.registrationsForType("backend.js.JsBackend"),
			"backend provider type not found: backend.js.JsBackend");

		assertTrue(BackendRegistry.registerProvider((new _M14OcamlOnlyPluginProvider()).registrations()) == 1, "expected dynamic plugin registration");
		final pluginJs = BackendRegistry.descriptorForTarget("js-native");
		assertTrue(pluginJs != null && pluginJs.implId == "plugin/js-native@ocaml-only-test", "dynamic plugin should resolve");
		BackendRegistry.clearDynamicRegistrations();
		assertTrue(BackendRegistry.descriptorForTarget("js-native") == null, "clearing dynamic registrations should remove plugin");

		assertOcamlOnlyMainTypecheck();
		Sys.println("STAGE0_OCAML_ONLY_BACKEND_GRAPH:PASS");
	}
	#end
}

#if !macro
private class _M14OcamlOnlyPluginProvider implements ITargetBackendProvider {
	public function new() {}

	public function registrations():Array<BackendRegistrationSpec> {
		final descriptor:backend.TargetDescriptor = {
			id: "js-native",
			implId: "plugin/js-native@ocaml-only-test",
			abiVersion: BackendAbi.VERSION,
			priority: 200,
			description: "Plugin JS backend under ocaml-only test",
			capabilities: {
				supportsNoEmit: true,
				supportsBuildExecutable: false,
				supportsCustomOutputFile: true
			},
			requires: {genIrVersion: BackendAbi.GEN_IR_VERSION, macroApiVersion: BackendAbi.MACRO_API_VERSION, hostCaps: []}
		};
		return [
			{
				descriptor: descriptor,
				create: function() return new TargetCoreBackend(descriptor, function(_program, _context) throw "plugin fixture should not emit")
			}
		];
	}
}
#end
