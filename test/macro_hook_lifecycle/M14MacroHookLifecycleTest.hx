import haxe.macro.Context;
import haxe.macro.Type;
#if !macro
import hxhx.Stage3HookSupport;
import hxhx.macro.InProcMacroSession;
import hxhx.macro.InProcMacroRuntime;
import hxhx.macro.MacroState;
import hxhxmacrohost.ContextHost;
import hxhxmacrohost.MacroDeclarationPlugin;
import hxhxmacrohost.MacroSyntaxWire;
#end

/** Run the same callbacks in Haxe 4.3.7 and through the project plugin wire. */
class M14MacroHookLifecycleTest {
	static final events:Array<String> = [];
	static var captured:Ref<ClassType>;

	static function check(ok:Bool, message:String):Void {
		if (!ok)
			throw message;
	}

	public static function register():Void {
		var choice:Ref<EnumType> = null;
		var saved:Type = null;
		var loadedExtra = false;
		Context.onAfterTyping(modules -> {
			final hasExtra = Lambda.exists(modules, m -> switch m {
				case TClassDecl(r) if (r.get().name == "HookExtra"): true;
				case _: false;
			});
			events.push(hasExtra ? "firstExtra" : "first");
			if (!loadedExtra) {
				loadedExtra = true;
				switch Context.getType("HookExtra") {
					case TInst(r, _) if (r.get().name == "HookExtra"):
					case _: throw "afterTyping extra lookup";
				}
			}
		});
		Context.onAfterTyping(modules -> {
			final hasExtra = Lambda.exists(modules, m -> switch m {
				case TClassDecl(r) if (r.get().name == "HookExtra"): true;
				case _: false;
			});
			if (hasExtra) {
				events.push("secondExtra");
				return;
			}
			events.push("second");
			var names = [];
			for (m in modules)
				switch m {
					case TClassDecl(r) if (r.get().name == "HookSubject"): names.push("class");
					case TEnumDecl(r) if (r.get().name == "Choice"):
						choice = r;
						names.push("enum");
					case TTypeDecl(r) if (r.get().name == "Alias"): names.push("alias");
					case TAbstract(r) if (r.get().name == "Key"): names.push("abstract");
					case _:
				}
			check(names.length == 4, "afterTyping declarations: " + names.join(","));
			switch Context.getType("HookSubject") {
				case TInst(r, _) if (r.get().module == "HookSubject"):
				case _: throw "afterTyping lookup";
			}
		});
		Context.onGenerate(_ -> {
			events.push("late1");
			Context.onGenerate(_ -> events.push("tooLate"));
			Context.onGenerate(_ -> events.push("lateNested"), false);
		}, false);
		Context.onGenerate(types -> {
			events.push("early1");
			var sawExtra = false;
			for (t in types)
				switch t {
					case TInst(r, _) if (r.get().name == "HookSubject"):
						saved = t;
						captured = r;
					case TInst(r, _) if (r.get().name == "HookExtra"):
						sawExtra = true;
					case _:
				}
			check(captured != null && captured.get().module == "HookSubject", "onGenerate class");
			check(sawExtra, "onGenerate missing HookExtra loaded in onAfterTyping");
			switch Context.getType("HookSubject") {
				case TInst(r, _) if (r.get().name == captured.get().name):
				case _: throw "onGenerate lookup";
			}
			Context.onGenerate(nested -> {
				check(nested.length == types.length, "nested payload");
				events.push("earlyNested");
			});
			Context.onGenerate(_ -> events.push("lateFromEarly"), false);
		});
		Context.onGenerate(_ -> events.push("early2"));
		Context.onGenerate(_ -> events.push("late2"), false);
		Context.onAfterGenerate(() -> {
			check(captured.get().name == "HookSubject" && choice.get().name == "Choice", "expired ref");
			check(Context.toComplexType(saved) != null, "expired type");
			events.push("post");
			Context.onAfterGenerate(() -> {
				events.push("postNested");
				final order = events.join(",");
				check(order == "second,first,secondExtra,firstExtra,early1,early2,earlyNested,late1,late2,lateFromEarly,lateNested,post,post2,postNested",
					order);
				Sys.println(order);
			});
		});
		Context.onAfterGenerate(() -> {
			events.push("post2");
		});
	}

	#if !macro
	static function main():Void {
		MacroState.reset();
		final file = "test/macro_hook_lifecycle/HookSubject.hx";
		final module = new ResolvedModule("HookSubject", file, ParserStage.parse(sys.io.File.getContent(file), file));
		final index = TyperIndex.buildHeaders([module]);
		final loader = new ModuleLoader(["test/macro_hook_lifecycle"], new haxe.ds.StringMap<String>(), index, _ -> false);
		loader.markResolvedAlready([module]);
		final typed = TyperStage.typeResolvedModule(module, index, loader, true);
		final modules = [typed];
		final impl = new InProcMacroSession((_, _) -> {
			return {
				declarations: ["Probe.init", "Probe.other", MacroDeclarationPlugin.HOOK_DISPATCH_KEY],
				runDeclaration: (key, payload, host) -> {
					ContextHost.call = host;
					Context.__enterCallScope();
					final response = switch key {
						case "Probe.init":
							register();
							MacroSyntaxWire.encodeInitResult("ok");
						case "Probe.other": MacroSyntaxWire.encodeInitResult("ok");
						case MacroDeclarationPlugin.HOOK_DISPATCH_KEY: MacroDeclarationPlugin.dispatchHook(payload, Context.__runHook);
						case _: throw "unregistered declaration";
					};
					Context.__exitCallScope();
					return response;
				},
				close: () -> {}
			};
		});
		final session = InProcMacroRuntime.wrap(impl);
		session.loadInitMacroPlugin("probe", "hooks");
		session.runInitDeclaration("Probe.init", []);
		final expandedPaths:Array<String> = [];
		final before = Stage3HookSupport.runBeforeGeneration(session, modules, index, loader, null,
			(discovered, current) -> Stage3HookSupport.finalizeDiscoveredModules(discovered, current, {
				index: index,
				loader: loader,
				checkpoint: () -> true,
				expandBatch: batch -> {
					for (rm in batch)
						expandedPaths.push(ResolvedModule.getModulePath(rm));
					return batch;
				}
			}));
		if (before.error != null)
			throw before.error;
		check(before.modules.length == 2, "expected HookExtra appended to typed modules");
		check(expandedPaths.indexOf("HookExtra") >= 0, "expected HookExtra to pass through expandBatch before typing");
		check(events.indexOf("post") == -1, "afterGenerate ran before emission");
		// A separate declaration call between the two phases must not expire captured refs.
		session.runInitDeclaration("Probe.other", []);
		final error = Stage3HookSupport.runAfterGeneration(session);
		if (error != null)
			throw error;
		check(events.indexOf("postNested") >= 0, "nested afterGenerate did not run");
		session.close();
		final expired = try {
			captured.get();
			false;
		} catch (e:String) {
			e.indexOf("unknown type handle") >= 0;
		}
		check(expired, "type handle survived teardown");
	}
	#end
}
