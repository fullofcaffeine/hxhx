/** Compare finite boolean and enum coverage with upstream; runtime evidence remains in the separate target test. */
class M14EnumSwitchCoverageProofTest {
	static function main():Void {
		// Literal spellings cannot prove a different input domain is exhausted.
		for (type in [
			TyType.unknown(),
			TyType.fromHintText('Dynamic'),
			TyType.fromHintText('Int'),
			TyType.fromHintText('Null<Bool>')
		])
			if (TyBooleanSwitchCoverage.proves(type, [PBool(true), PBool(false)]))
				throw 'boolean patterns incorrectly covered ' + type.getSemanticKey();
		final simple = 'enum Choice{North;Middle;South;}';
		final cases = [
			{
				name: 'bool_complete',
				decl: '',
				type: 'Bool',
				arms: 'case true:1;case false:2;',
				accepted: true
			},
			{
				name: 'bool_alternatives',
				decl: '',
				type: 'Bool',
				arms: 'case true | false:1;',
				accepted: true
			},
			{
				name: 'bool_capture',
				decl: '',
				type: 'Bool',
				arms: 'case saved = true:1;case false:2;',
				accepted: true
			},
			{
				name: 'bool_missing',
				decl: '',
				type: 'Bool',
				arms: 'case true:1;',
				accepted: false
			},
			{
				name: 'bool_duplicate',
				decl: '',
				type: 'Bool',
				arms: 'case true | true:1;',
				accepted: false
			},
			{
				name: 'bool_guarded',
				decl: '',
				type: 'Bool',
				arms: 'case true if(false):1;case false:2;',
				accepted: false
			},
			{
				name: 'singletons',
				decl: simple,
				type: 'Choice',
				arms: 'case North:1;case Middle:2;case South:3;',
				accepted: true
			},
			{
				name: 'alternatives',
				decl: simple,
				type: 'Choice',
				arms: 'case North | Middle:1;case South:3;',
				accepted: true
			},
			{
				name: 'qualified',
				decl: simple,
				type: 'Choice',
				arms: 'case Choice.North:1;case Choice.Middle:2;case Choice.South:3;',
				accepted: true
			},
			{
				name: 'payload',
				decl: 'enum Choice{Empty;Item(n:Int);}',
				type: 'Choice',
				arms: 'case Empty:0;case Item(n):n;',
				accepted: true
			},
			{
				name: 'generic_payload',
				decl: 'enum Choice<T>{Empty;Item(value:T);}',
				type: 'Choice<Int>',
				arms: 'case Empty:0;case Item(n):n;',
				accepted: true
			},
			{
				name: 'record_payload',
				decl: 'enum Choice{Empty;Item(value:{n:Int});}',
				type: 'Choice',
				arms: 'case Empty:0;case Item({n:n}):n;',
				accepted: true
			},
			{
				name: 'null_case',
				decl: simple,
				type: 'Null<Choice>',
				arms: 'case null:0;case North:1;case Middle:2;case South:3;',
				accepted: true
			},
			{
				name: 'missing',
				decl: simple,
				type: 'Choice',
				arms: 'case North:1;case Middle:2;',
				accepted: false
			},
			{
				name: 'duplicate',
				decl: simple,
				type: 'Choice',
				arms: 'case North | North:1;case Middle:2;',
				accepted: false
			},
			{
				name: 'guard',
				decl: simple,
				type: 'Choice',
				arms: 'case North if(false):1;case Middle:2;case South:3;',
				accepted: false
			},
			{
				name: 'literal_payload',
				decl: 'enum Choice{Empty;Item(n:Int);}',
				type: 'Choice',
				arms: 'case Empty:0;case Item(1):1;',
				accepted: false
			},
			{
				name: 'array_payload',
				decl: 'enum Choice{Empty;Item(values:Array<Int>);}',
				type: 'Choice',
				arms: 'case Empty:0;case Item([n]):n;',
				accepted: false
			},
			{
				name: 'foreign',
				decl: simple + 'enum Other{North;Middle;South;}',
				type: 'Choice',
				arms: 'case Other.North:1;case Other.Middle:2;case Other.South:3;',
				accepted: false
			},
			{
				name: 'enum_bool_payload_pair',
				decl: 'enum Op{Unary(n:Int,postFix:Bool,k:Int);Loop(c:Int,b:Int,normalWhile:Bool);}',
				type: 'Op',
				arms: 'case Unary(n,true,k):n+k;case Unary(n,false,k):n-k;case Loop(c,b,true):c;case Loop(c,b,false):b;',
				accepted: true
			},
			{
				name: 'enum_bool_payload_or',
				decl: 'enum Op{Unary(n:Int,postFix:Bool);}',
				type: 'Op',
				arms: 'case Unary(n,true | false):n;',
				accepted: true
			},
			{
				name: 'enum_bool_payload_capture',
				decl: 'enum Op{Unary(n:Int,postFix:Bool);}',
				type: 'Op',
				arms: 'case Unary(n,flag=true):n;case Unary(n,false):0;',
				accepted: true
			},
			{
				name: 'enum_two_bools_complete',
				decl: 'enum Pair{P(a:Bool,b:Bool);}',
				type: 'Pair',
				arms: 'case P(true,_):1;case P(false,true):2;case P(false,false):3;',
				accepted: true
			},
			{
				name: 'enum_bool_typedef',
				decl: 'typedef Flag = Bool;enum Box{B(f:Flag);}',
				type: 'Box',
				arms: 'case B(true):1;case B(false):0;',
				accepted: true
			},
			{
				name: 'enum_bool_missing_false',
				decl: 'enum Op{Unary(n:Int,postFix:Bool);}',
				type: 'Op',
				arms: 'case Unary(n,true):n;',
				accepted: false
			},
			{
				name: 'enum_bool_missing_true',
				decl: 'enum Op{Unary(n:Int,postFix:Bool);}',
				type: 'Op',
				arms: 'case Unary(n,false):n;',
				accepted: false
			},
			{
				name: 'enum_bool_guarded',
				decl: 'enum Op{Unary(n:Int,postFix:Bool);}',
				type: 'Op',
				arms: 'case Unary(n,true) if(n>0):n;case Unary(n,false):0;',
				accepted: false
			},
			{
				name: 'enum_bool_refutable_sibling',
				decl: 'enum Op{Unary(n:Int,postFix:Bool);}',
				type: 'Op',
				arms: 'case Unary(1,true):1;case Unary(n,false):n;',
				accepted: false
			},
			{
				name: 'enum_null_bool_pair',
				decl: 'enum Box{B(f:Null<Bool>);}',
				type: 'Box',
				arms: 'case B(true):1;case B(false):0;',
				accepted: false
			},
			{
				name: 'enum_opt_bool_pair',
				decl: 'enum Box{B(?f:Bool);}',
				type: 'Box',
				arms: 'case B(true):1;case B(false):0;',
				accepted: false
			},
			{
				name: 'enum_two_bools_missing',
				decl: 'enum Pair{P(a:Bool,b:Bool);}',
				type: 'Pair',
				arms: 'case P(true,true):1;case P(true,false):2;case P(false,true):3;',
				accepted: false
			}
		];
		for (entry in cases) {
			final root = '.tmp/enum-coverage-boundaries/' + entry.name;
			sys.FileSystem.createDirectory(root);
			final path = root + '/Main.hx';
			final source = entry.decl + 'class Main{static function read(v:' + entry.type + '):Int return switch(v){' + entry.arms
				+ '};static function main():Void{}}';
			sys.io.File.saveContent(path, source);
			final upstream = new sys.io.Process('node_modules/.bin/haxe', ['-cp', root, '-main', 'Main', '-neko', root + '/upstream.n']);
			final output = upstream.stdout.readAll().toString();
			final error = upstream.stderr.readAll().toString();
			final code = upstream.exitCode();
			upstream.close();
			if ((code == 0) != entry.accepted)
				throw entry.name + ' upstream decision differs: ' + output + error;
			var localAccepted = false;
			var diagnostic = '';
			try {
				final module = new ResolvedModule('Main', path, ParserStage.parse(source, path));
				final typed = TyperStage.typeResolvedModule(module, TyperIndex.build([module]));
				final functions = [for (owner in typed.getTypedClasses()) for (fn in owner.getFunctions()) fn];
				final revisions = functions.map(CompilerTypedTreeRevision.functionBody);
				typed.getBackendProjection();
				for (i in 0...functions.length) {
					if (revisions[i] != CompilerTypedTreeRevision.functionBody(functions[i]))
						throw 'authored switch changed';
					final lowered = TypedControlLowering.functionBody(functions[i]);
					if (CompilerTypedTreeRevision.functionBody(lowered) != CompilerTypedTreeRevision.functionBody(TypedControlLowering.functionBody(lowered)))
						throw 'switch lowering changed on repeated application';
				}
				localAccepted = true;
			} catch (error:haxe.Exception) {
				diagnostic = error.message;
			}
			if (localAccepted != entry.accepted)
				throw entry.name + ' local decision differs: ' + diagnostic;
			if (!localAccepted
				&& diagnostic.indexOf('exact exhaustive coverage') < 0
				&& diagnostic.indexOf('constructor belongs to another enum') < 0)
				throw entry.name + ' failed for an unrelated reason: ' + diagnostic;
			Sys.println('ENUM_COVERAGE_BOUNDARY:PASS ' + entry.name);
		}
		final otherMode = 'package other; enum abstract Mode(Int) { var fast = 1; var slow = 2; }';
		final otherLowerEnum = 'package other; enum LowerEnum { low; High; }';
		final otherSecret = 'package other; class Secret { static final hidden = new Secret(); public function new() {} }';
		final otherFoo = 'package other; class Foo { public static final one = new Foo(); public function new() {} }';
		final crossModuleCases = [
			{
				name: 'cross_mod_ea_wrap_missing',
				otherModule: 'other.Mode',
				otherPath: 'other/Mode.hx',
				otherSource: otherMode,
				mainSource: 'enum Box { Wrap(m:other.Mode); } class Main { static function read(v:Box):Int return switch(v) { case Wrap(fast): 1; }; static function main():Void {} }',
				accepted: false
			},
			{
				name: 'cross_mod_ea_wrap_local_shadow',
				otherModule: 'other.Mode',
				otherPath: 'other/Mode.hx',
				otherSource: otherMode,
				mainSource: 'enum Box { Wrap(m:other.Mode); } class Main { static function read(v:Box):Int { var fast = 99; return switch(v) { case Wrap(fast): 1; }; } static function main():Void {} }',
				accepted: false
			},
			{
				name: 'cross_mod_ea_wrap_method_shadow',
				otherModule: 'other.Mode',
				otherPath: 'other/Mode.hx',
				otherSource: otherMode,
				mainSource: 'enum Box { Wrap(m:other.Mode); } class Main { function fast():Int return 99; function read(v:Box):Int return switch(v) { case Wrap(fast): 1; }; static function main():Void {} }',
				accepted: false
			},
			{
				name: 'cross_mod_null_ea_wrap_missing',
				otherModule: 'other.Mode',
				otherPath: 'other/Mode.hx',
				otherSource: otherMode,
				mainSource: 'enum Box { Wrap(m:Null<other.Mode>); } class Main { static function read(v:Box):Int return switch(v) { case Wrap(null): 0; case Wrap(fast): 1; }; static function main():Void {} }',
				accepted: false
			},
			{
				name: 'cross_mod_ea_alias_wrap_missing',
				otherModule: 'other.Mode',
				otherPath: 'other/Mode.hx',
				otherSource: otherMode,
				mainSource: 'typedef AliasMode = other.Mode; enum Box { Wrap(m:AliasMode); } class Main { static function read(v:Box):Int return switch(v) { case Wrap(fast): 1; }; static function main():Void {} }',
				accepted: false
			},
			{
				name: 'cross_mod_lower_enum_wrap_missing',
				otherModule: 'other.LowerEnum',
				otherPath: 'other/LowerEnum.hx',
				otherSource: otherLowerEnum,
				mainSource: 'enum Box { Wrap(e:other.LowerEnum); } class Main { static function read(v:Box):Int return switch(v) { case Wrap(low): 1; }; static function main():Void {} }',
				accepted: false
			},
			{
				name: 'cross_mod_private_static_final_capture',
				otherModule: 'other.Secret',
				otherPath: 'other/Secret.hx',
				otherSource: otherSecret,
				mainSource: 'class Main { static function read(v:other.Secret):Int return switch(v) { case hidden: 1; }; static function main():Void {} }',
				accepted: true
			},
			{
				name: 'cross_mod_public_static_final_constant',
				otherModule: 'other.Foo',
				otherPath: 'other/Foo.hx',
				otherSource: otherFoo,
				mainSource: 'class Main { static function read(v:other.Foo):Int return switch(v) { case one: 1; }; static function main():Void {} }',
				accepted: false
			},
			{
				name: 'cross_mod_unimported_ea_on_int_capture',
				otherModule: 'other.Mode',
				otherPath: 'other/Mode.hx',
				otherSource: otherMode,
				mainSource: 'class Main { static function read(v:Int):Int return switch(v) { case fast: fast; }; static function main():Void {} }',
				accepted: true
			}
		];
		for (entry in crossModuleCases) {
			final root = '.tmp/enum-coverage-boundaries/' + entry.name;
			sys.FileSystem.createDirectory(root + '/other');
			final otherFullPath = root + '/' + entry.otherPath;
			final mainFullPath = root + '/Main.hx';
			sys.io.File.saveContent(otherFullPath, entry.otherSource);
			sys.io.File.saveContent(mainFullPath, entry.mainSource);
			final upstream = new sys.io.Process('node_modules/.bin/haxe', ['-cp', root, '-main', 'Main', '-neko', root + '/upstream.n']);
			final output = upstream.stdout.readAll().toString();
			final error = upstream.stderr.readAll().toString();
			final code = upstream.exitCode();
			upstream.close();
			if ((code == 0) != entry.accepted)
				throw entry.name + ' upstream decision differs: ' + output + error;
			var localAccepted = false;
			var diagnostic = '';
			try {
				final otherMod = new ResolvedModule(entry.otherModule, otherFullPath, ParserStage.parse(entry.otherSource, otherFullPath));
				final mainMod = new ResolvedModule('Main', mainFullPath, ParserStage.parse(entry.mainSource, mainFullPath));
				final typed = TyperStage.typeResolvedModule(mainMod, TyperIndex.build([otherMod, mainMod]));
				final functions = [for (owner in typed.getTypedClasses()) for (fn in owner.getFunctions()) fn];
				final revisions = functions.map(CompilerTypedTreeRevision.functionBody);
				typed.getBackendProjection();
				for (i in 0...functions.length) {
					if (revisions[i] != CompilerTypedTreeRevision.functionBody(functions[i]))
						throw 'authored switch changed';
					final lowered = TypedControlLowering.functionBody(functions[i]);
					if (CompilerTypedTreeRevision.functionBody(lowered) != CompilerTypedTreeRevision.functionBody(TypedControlLowering.functionBody(lowered)))
						throw 'switch lowering changed on repeated application';
				}
				localAccepted = true;
			} catch (error:haxe.Exception) {
				diagnostic = error.message;
			}
			if (localAccepted != entry.accepted)
				throw entry.name + ' local decision differs: ' + diagnostic;
			if (!localAccepted && diagnostic.indexOf('exact exhaustive coverage') < 0)
				throw entry.name + ' failed for an unrelated reason: ' + diagnostic;
			Sys.println('ENUM_COVERAGE_BOUNDARY:PASS ' + entry.name);
		}
	}
}
