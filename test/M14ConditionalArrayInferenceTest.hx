/**
	A conditional shares the original empty Array child with its complete peer.
	Keep aliases, transactional failure and replay observable independently of
	printed type names; generated execution checks branch effects and values.
 */
class M14ConditionalArrayInferenceTest {
	static function main():Void {
		checkOccurrences();
		checkNullable();
		checkArrayPeers();
		checkRecords();
		final declarations = 'typedef Rows<T>=Array<T>;class Item{public var value:Int;public function new(value:Int){this.value=value;}}'
			+ 'class Holder{public var rows:Null<Array<Item>>;public function new(rows:Null<Array<Item>>){this.rows=rows;}}'
			+ 'class Owner<T>{var rows:Rows<T>;public function new(rows:Rows<T>){this.rows=rows;}'
			+ 'public function select(flag:Bool):Rows<T>{var selected=flag?[]:rows;return selected;}}';
		final helpers = 'class Main{static function members():{items:Array<Item>}{return {items:[new Item(7)]};}'
			+ 'static function take(items:Array<Item>):Void{for(item in items)trace(item.value);}';
		for (entry in [
			{
				name: "optional_field",
				body: 'var box:{?rows:Array<Item>}={};var items=box.rows==null?[]:box.rows;for(item in items)trace(item.value);',
				accepted: true
			},
			{
				name: "nullable_class_field",
				body: 'var holder=new Holder([new Item(7)]);var items:Array<Item>=holder.rows==null?[]:holder.rows;for(item in items)trace(item.value);',
				accepted: true
			},
			{name: "empty_left", body: 'var member=members();var items=member.items==null?[]:member.items;take(items);', accepted: true},
			{name: "empty_right", body: 'var member=members();var items=member.items!=null?member.items:[];take(items);', accepted: true},
			{name: "source_if_left", body: 'var member=members();var items=if(false) [] else member.items;take(items);', accepted: true},
			{name: "source_if_right", body: 'var member=members();var items=if(true) member.items else [];take(items);', accepted: true},
			{
				name: "block_value_loop",
				body: 'var items=if(false){[];}else{var member=members();member.items;};for(item in items)trace(item.value);',
				accepted: true
			},
			{
				name: "record_value_loop",
				body: 'var group=true?members():{items:[]};var items=group.items;for(item in items)trace(item.value);',
				accepted: true
			},
			{
				name: "block_shadowing",
				body: 'var peer=["outside"];var items=if(false){var peer=[];peer;}else members().items;take(items);peer.push("again");',
				accepted: true
			},
			{name: "written_context", body: 'var member=members();var items:Array<Item>=false?[]:member.items;take(items);', accepted: true},
			{
				name: "alias_write",
				body: 'var left=[];var right:Array<Int>=[1];var selected=true?left:right;var copy=selected;copy.push(7);var value:Int=left[0];',
				accepted: true
			},
			{name: "alias_wrong_write", body: 'var left=[];var right:Array<Int>=[1];var selected=true?left:right;left.push("wrong");', accepted: false},
			{name: "applied_alias", body: 'var owner=new Owner<Int>([7]);var selected=owner.select(false);var value:Int=selected[0];', accepted: true},
			{name: "explicit_dynamic", body: 'var peer:Array<Dynamic>=[7];var selected=true?[]:peer;selected.push("text");', accepted: true},
			{name: "wrong_nonempty", body: 'var peer:Array<Int>=[7];var selected:Array<Int>=true?["wrong"]:peer;', accepted: false},
			{
				name: "branch_declarations",
				body: 'var peer:Array<Int>=[7];var selected=true?[]:{var same=peer;same;};var other=if(false) [] else {var same=peer;same;};var value:Int=selected.length+other[0];',
				accepted: true
			}
		]) {
			final root = JsRuntimeFixture.reserveOutput();
			final path = root + "/Main.hx";
			final source = declarations + helpers + 'static function main():Void{' + entry.body + '}}';
			sys.io.File.saveContent(path, source);
			upstream(root, entry.accepted);
			var typed:Null<TypedModule> = null;
			try {
				typed = M14Stage3RuntimeFixture.typeMain({source: source, path: path, root: root});
				typed.getBackendProjection();
			} catch (error:TyperError) {
				if (entry.accepted
					|| error.message.indexOf("not compatible") < 0
					&& error.message.indexOf("No compatible") < 0
					&& !(entry.name == "alias_wrong_write"
						&& error.message == "member call conflicts with generic constructor constraints"))
					throw error;
			}
			if ((typed != null) != entry.accepted)
				throw "conditional Array acceptance differs: " + entry.name;
			if (typed != null) {
				var observed = false;
				for (owner in typed.getTypedClasses())
					for (method in owner.getFunctions())
						if (HxFunctionDecl.getName(method.getSourceDeclaration()) == "main")
							for (local in method.getEnvironment().getLocals())
								if (["items", "selected", "left"].indexOf(local.getName()) >= 0) {
									final result = TyAliasExpansion.reveal(local.getType());
									if (result.isNullable() != (entry.name == "optional_field"))
										throw "conditional Array nullability differs: " + entry.name;
									final type = result.unwrapNull();
									final expected = entry.name == "explicit_dynamic" ? "dynamic" : entry.name.indexOf("alias") >= 0
										|| entry.name == "branch_declarations" ? "primitive:Int" : "nominal:Main.Item";
									if (type.getNominalIdentity() == null
										|| type.getNominalIdentity().getCanonicalName() != "Array"
										|| type.getTypeArguments().length != 1
										|| type.getTypeArguments()[0].getSemanticKey() != expected)
										throw "conditional Array lost its exact child: " + entry.name + type.getSemanticKey();
									observed = true;
								}
				if (!observed)
					throw "conditional Array observer missed its local: " + entry.name;
			}
			Sys.println("CONDITIONAL_ARRAY_INFERENCE:PASS " + entry.name);
		}
		checkRuntime();
	}

	/** A null field must not erase the element type inferred from a different field. */
	static function checkRecords():Void {
		final root = JsRuntimeFixture.reserveOutput();
		final path = root + "/Main.hx";
		final prefix = 'enum Kind { Pear; Pair(a:{n:Int},b:{s:String}); } class Box { public final size:Int; public function new(n:Int) size=n; }
			typedef Read = {final x:Int;}
			typedef Write = {var x:Int;}
			typedef Result = {final steps:Array<Int>; final done:Bool; final entry:Null<Int>;}
			class Main {
				static function choose(flag:Bool, value:Result) {
					final selected:Result = flag ? value : {steps:[], done:true, entry:null};
					return selected.done;
				}
				static extern inline function read(row:{final size:Int;}):Int return row.size;
				static function f1() return {x:1,y:"a"};
				static function f2() return {x:2,y:3};
				static function change(row:Write) row.x++;
			static function f(a:Dynamic,b:{final x:Int;},?c:Int):Void {}
			static function g(?a:{final x:Int;},?b:Dynamic):Void {}
			static function h<T>(a:{final x:T;},?b:Int):Void {}
			static function count(xs:Array<Int>) return xs.length;';
		final source = prefix
			+ 'static function main() {
			final a = true ? {x:1,y:null} : {x:2,y:3};
			final b = if (true) {x:1,y:"yes"} else {x:2,y:null};
			final c = switch 1 {case 1: {x:1,y:null}; default: {x:2,y:Pear};};
			final d = [{x:1,y:new Box(1)}, {x:2,y:null}][0];
			final e = true ? {x:1,y:null} : {x:2,y:{n:1}};
			final f = false ? {x:1,y:3} : {x:2,y:null};
			final g = true ? {x:1,y:"a",z:3} : {x:2,y:null};
			final h = true ? {x:1,y:2} : {x:2,y:3.5};
			final i = true ? f : a;
			final j = true ? a : f;
			final xs = [a.x,b.x,c.x,d.x,e.x,f.x];
			count(xs);
		}}';
		sys.io.File.saveContent(path, source);
		upstream(root, true);
		final typed = M14Stage3RuntimeFixture.typeMain({source: source, path: path, root: root});
		final payloads = new Array<String>();
		for (owner in typed.getTypedClasses())
			for (method in owner.getFunctions())
				if (HxFunctionDecl.getName(method.getSourceDeclaration()) == "main")
					for (local in method.getEnvironment().getLocals()) {
						final type = local.getType();
						if (local.getName() == "xs")
							payloads.push(type.getSemanticKey());
						else {
							final field = TyStructuralFieldRead.resolveField(type, "y") ?? throw type.getSemanticKey();
							if (field.isOptional)
								throw type.getSemanticKey();
							payloads.push(field.type.getCanonicalDisplay());
						}
					}
		if (payloads.join(",") != "Null<Int>,String,Null<Main.Kind>,Main.Box,Null<{var n:Int;}>,Int,Null<String>,Float,Int,Null<Int>,nominal:Array<primitive:Int>")
			throw payloads;
		final effects = prefix
			+ 'static function main() {
			var a:Dynamic = [{x:1,y:3},{x:2,y:"a"}]; var b:Any = [{x:1,y:3},{x:2,y:"a"}];
			var a2:Any = switch 1 { case 1: (null:Null<Read>); default: ({x:2}:Read); };
			if(true) f1() else f2(); true ? f1() : f2(); final n = { if(true) f1() else f2(); 0; };
			var rows:Array<{x:Int}> = [{x:7}]; var view:Array<Read> = rows;
			var setterRows:Array<{var x(default,set):Int;}> = []; var setterView:Array<Read> = setterRows;
			f(true ? {y:1} : {y:2}, {x:3}); g(true ? {y:1} : {y:2}); h(true ? {x:1} : {x:2});
			switch 1 { case 1: f1(); default: f2(); }
			var ro:{var x(default,never):Int;} = {x:1}; var rw:Write = {x:2}; var m = true ? ro : rw;
			var nro:Null<{var x(default,never):Int;}> = {x:1}; var nr1 = true ? nro : rw; var nr2 = true ? rw : nro;
			var b2:Any = true ? {x:1,y:3} : {x:2,y:"a"};
			final fixed:{final size:Int;} = {size:8}; read(true ? {size:7} : fixed);
			trace(read(new Box(7)));
		}}';
		sys.io.File.saveContent(path, effects);
		upstream(root, true);
		final checked = M14Stage3RuntimeFixture.typeMain({source: effects, path: path, root: root});
		for (cls in checked.getTypedClasses())
			for (method in cls.getFunctions())
				if (HxFunctionDecl.getName(method.getSourceDeclaration()) == "main")
					for (local in method.getEnvironment().getLocals())
						if (local.getName() == "nr1" || local.getName() == "nr2")
							if (!local.getType().isNullable() || local.getType().unwrapNull().isNullable())
								throw local.getName() + " double-wrapped: " + local.getType().getSemanticKey();
		JsRuntimeFixture.assertRuntime(checked, "Main", "7\n");
		for (body in [
			'var a:Write={x:1}; var r:Read=true?a:{x:2};',
			'var s:{x:Int,y:Float}={x:1,y:1.5}; var t:{x:Int,y:Int}={x:3,y:3}; var r=true?(false?{x:2,y:2.5}:s):t;',
			'var xs:Array<{var x:Int; var y:String;}>=[]; var ys:Array<{@:optional var a:Int; final x:Int;}>=xs;',
			'var r=true?{y:[1]}:{y:["a"]};',
			'final r=true?{y:new StringBuf()}:{y:new haxe.ds.List<Int>()};',
			'var a:{y:Int}={y:2}; var b:{y:Float}={y:3.5}; final r=true?a:b;',
			'var a:{function f():Int;}=null; var b:{final f:()->Int;}=null; final r=true?a:b;',
			'var a:{var x(get,never):Int;}=null; var b:Write=null; final r=true?a:b;',
			'final r = true ? {x:1,y:"a"} : {x:2,y:3};',
			'final r = [{x:1,y:3},{x:2,y:"a"}];',
			'final a:Read={x:1}; final b:Write={x:2}; final r=true?a:b;',
			'final a:Read={x:1}; final b:Write={x:2}; final r=true?b:a;'
		])
			reject(root, prefix, body);
		reject(root, prefix, 'final a:Read={x:1}; change(a);', "No compatible method signature for change");
		reject(root, prefix, 'var w:Null<Write>={x:1}; var r:Read=w;', "not compatible");
		final badReturn = 'typedef Read={final x:Int;} typedef Write={var x:Int;} class Main { static function bad():Read { var w:Write={x:1}; return w; } static function main() bad(); }';
		sys.io.File.saveContent(path, badReturn);
		upstream(root, false);
		try {
			M14Stage3RuntimeFixture.typeMain({source: badReturn, path: path, root: root});
			throw "accepted Write return for Read";
		} catch (error:TyperError) {
			if (error.message.indexOf("not compatible") < 0)
				throw error;
		}
		reject(root, 'import haxe.macro.Expr; class Main {', 'final e:Expr={expr:EConst(CInt("1")),pos:{file:"a",min:"x",max:3}};');
		for (name in sys.FileSystem.readDirectory(root))
			sys.FileSystem.deleteFile(root + "/" + name);
		sys.FileSystem.deleteDirectory(root);
	}

	/** Only the result can be null. Both the literal and the loop keep the exact element type. */
	static function checkNullable():Void {
		final root = JsRuntimeFixture.reserveOutput();
		final path = root + "/Main.hx";
		final declarations = 'import haxe.ds.ReadOnlyArray;
			typedef MaybeInts = Null<Array<Int>>;
			typedef Ints = Array<Int>;
			class Item { public function new() {} }
			class Other { public function new() {} }
			class Main {
			static function read():Null<Array<Int>> return [7];
			static function readItems():Null<Array<Item>> return [];';
		final source = declarations
			+ '
			// A written Dynamic result accepts each branch independently.
			static function mixed(n:Int):Dynamic return switch (n) {
				case 0: (null:Null<Item>);
				case 1: "absent";
				default: [1];
			};
			static function main() {
				final box:{rows:Null<Array<Int>>} = {rows:read()};
				final guarded = box.rows == null ? [] : box.rows;
				final mirrored = box.rows != null ? box.rows : [];
				final plain:Array<Int> = [];
				final written:MaybeInts = plain;
				final copied = written;
				final selected = switch (1) { case 0: []; default: (read():MaybeInts); };
				final alias:Null<Ints> = [1];
				final chosen = switch (1) { case 0: []; default: alias; };
				for (item in chosen) trace(item);
				final map = new haxe.ds.StringMap<Array<String>>();
				map.set("key", ["pear"]);
				final nested:Null<Array<Array<Int>>> = [[3]];
				final right = true ? read() : [];
				final left = false ? [] : read();
				final reversed = if (false) [] else read();
				final words = if (map.exists("key")) map.get("key") else [];
				final rows = switch (1) { case 0: []; case 1: nested; default: []; };
				for (number in right) trace(number);
				for (word in words) trace(word);
				for (row in rows) trace(row);
			}
		}';
		sys.io.File.saveContent(path, source);
		upstream(root, true);
		final typed = M14Stage3RuntimeFixture.typeMain({source: source, path: path, root: root});
		typed.getBackendProjection();
		final expected = [
			"guarded" => "Null<Array<Int>>",
			"mirrored" => "Null<Array<Int>>",
			"plain" => "Array<Int>",
			"copied" => "Null<Array<Int>>",
			"selected" => "Null<Array<Int>>",
			"chosen" => "Null<Array<Int>>",
			"item" => "Int",
			"right" => "Null<Array<Int>>",
			"left" => "Null<Array<Int>>",
			"reversed" => "Null<Array<Int>>",
			"words" => "Null<Array<String>>",
			"rows" => "Null<Array<Array<Int>>>",
			"number" => "Int",
			"word" => "String",
			"row" => "Array<Int>"
		];
		var replayed = false;
		for (owner in typed.getTypedClasses())
			for (method in owner.getFunctions()) {
				for (statement in method.getBody().getStatements())
					if (statement.getTag() == TypedStmt.TypedStmtTag.Var && statement.getNames()[0] == "chosen") {
						final result = statement.getExpressions()[0].getType();
						if (!result.isNullable() || TyAliasExpansion.revealNonNullable(result).getCanonicalDisplay() != "Array<Int>")
							throw "switch replay lost the nullable array alias";
						replayed = true;
					}
				final environment = method.getEnvironment() ?? throw "missing environment for nullable array checks";
				for (local in environment.getLocals()) {
					final name = local.getName();
					if (expected.exists(name) && expected.get(name) != TyAliasExpansion.reveal(local.getType()).getCanonicalDisplay())
						throw name + " got " + local.getType().getCanonicalDisplay();
					expected.remove(name);
				}
			}
		if (!replayed || expected.iterator().hasNext())
			throw "missing nullable Array observation";
		for (body in [
			'final values = switch (1) { case 0: read(); case 1: []; default: ["wrong"]; };',
			'final values = switch (1) { case 0: ["wrong"]; case 1: []; default: read(); };',
			'final values = true ? (read():MaybeInts) : ["wrong"];',
			'final values = true ? read() : [new Item()];',
			'final values = true ? readItems() : [new Other()];',
			'final values = true ? (null:Null<Item>) : [];',
			'final values = true ? read() : ["wrong"];',
			'final values = true ? (null:Null<Int>) : [];',
			'var text:Null<String> = "x"; final values = text != null ? text : [1];',
			'var view:Null<ReadOnlyArray<Int>> = [1]; final values = view != null ? view : ["wrong"];',
			'var view:Null<ReadOnlyArray<Int>> = [1]; var n:Null<Int> = 1; final values = switch (1) { case 0: view; case 1: n; default: []; };',
			'var record:Null<{length:Int}> = null; final values = record != null ? record : [];',
			'function choose<T:String>(?xs:T) return xs == null ? [] : xs; choose("x");',
			'for (x in (null:Null<Int>)) trace(x);'
		]) {
			reject(root, declarations, body);
		}
		Sys.println("CONDITIONAL_ARRAY_INFERENCE:PASS nullable");
	}

	/** An array can satisfy a structural contract or a declared conversion even when its element is still open. */
	static function checkArrayPeers():Void {
		final root = JsRuntimeFixture.reserveOutput();
		final path = root + "/Main.hx";
		final declarations = 'import haxe.ds.ReadOnlyArray;
			typedef Entry = {name:String, ?active:Bool};
			abstract Input(Array<Int>) from Array<Int> {}
			abstract Output(Array<Int>) to Array<Int> {}
			abstract Converted(Array<Int>) {
				function new(values:Array<Int>) this = values;
				@:from public static function make(values:Array<Int>):Converted return new Converted(values);
			}
			class Main {';
		final source = declarations
			+ '
				static function iterable(?xs:Iterable<Int>) return xs != null ? xs : [1];
				static function size(?xs:{var length(default,null):Int;}) return xs == null ? [] : xs;
				static function view(?xs:ReadOnlyArray<Int>) return xs != null ? xs : [];
				static function entries(?xs:Array<Entry>) return xs != null ? xs : [{name:"first"}];
				static function bounded<T:Array<Int>>(?xs:T) return xs != null ? xs : [];
				static function input(?xs:Input) return xs != null ? xs : [];
				static function output(?xs:Output) return xs == null ? [] : xs;
				static function converted(?xs:Converted):Converted return xs != null ? xs : [];
				static function main() {
					iterable(); size(); view(); entries(); bounded(); input(); output(); converted();
				}
			}';
		sys.io.File.saveContent(path, source);
		upstream(root, true);
		M14Stage3RuntimeFixture.typeMain({source: source, path: path, root: root}).getBackendProjection();
		// A conversion method needs a declared result. Its backing array alone cannot select it.
		reject(root, declarations, 'var xs:Null<Converted> = null; final values = xs != null ? xs : [];');
		Sys.println("CONDITIONAL_ARRAY_INFERENCE:PASS array_peers");
	}

	static function reject(root:String, declarations:String, body:String, ?diagnostic:String):Void {
		final path = root + "/Main.hx";
		final invalid = declarations + 'static function main() {' + body + '}}';
		sys.io.File.saveContent(path, invalid);
		upstream(root, false);
		try {
			M14Stage3RuntimeFixture.typeMain({source: invalid, path: path, root: root});
			throw "accepted incompatible array branch or loop " + body;
		} catch (error:TyperError) {
			if (diagnostic != null ? error.message.indexOf(diagnostic) < 0 : error.message.indexOf("not compatible") < 0
				&& error.message.indexOf("no field iterator") < 0)
				throw error;
		}
	}

	/** Original terms survive aliasing, failed late fields and read-only replay. */
	static function checkOccurrences():Void {
		final index = TyperIndex.build([
			new ResolvedModule("Array", "Array.hx", ParserStage.parse("extern class Array<T>{}", "Array.hx")),
			new ResolvedModule("Ints", "Ints.hx", ParserStage.parse("typedef Ints = Array<Int>;", "Ints.hx"))
		]);
		final array = new TyNominalTypeId("Array");
		final intArray = TyType.nominal(array, [TyType.fromHintText("Int")]);
		// Ordinary source resolution can expand Ints before replay. Keep its declaration here.
		final aliasType = TyType.nullable(index.resolveAliasDeclaration(index.getModuleDeclarations("Ints")[0]));
		if (aliasType.unwrapNull().getAliasDefinition() == null || TyType.unify(aliasType, intArray) != null)
			throw "ordinary unification must leave the written alias alone";
		for (candidate in [TyType.unifyMin(aliasType, intArray), TyType.unifyMin(intArray, aliasType)]) {
			final joined = candidate ?? throw "a solved literal did not join with an alias inside Null";
			if (!joined.isNullable() || TyAliasExpansion.revealNonNullable(joined).getSemanticKey() != intArray.getSemanticKey())
				throw "alias join lost nullability or the array element type";
		}
		final stringArray = TyType.nominal(array, [TyType.fromHintText("String")]);
		final scope = new TyFunctionEnv("conditional-array", [], [], TyType.unknown(), TyType.unknown());
		final inference = scope.getInference();
		final children:Array<HxExpr> = [];
		final empty:HxExpr = EArrayDecl(children);
		final peer:HxExpr = EIdent("peer");
		final source:HxExpr = ETernary(EBool(true), empty, peer);
		final incomplete = inference.inferredArray(empty, array);
		final original = inference.sourceTerm(empty, scope);
		if (inference.conditionalArrayResult(source, incomplete, original, intArray, null, index).getSemanticKey() != intArray.getSemanticKey()
			|| inference.sourceTerm(source, scope) != original
			|| inference.expressionType(empty, TyType.unknown(), scope).getSemanticKey() != intArray.getSemanticKey())
			throw "conditional did not retain its original child";
		final alias = scope.declareLocal("copy", intArray);
		inference.recordLocal(alias, inference.sourceTerm(source, scope));
		if (inference.constrain([EIdent("copy")], [stringArray], scope, index) || inference.sourceTerm(EIdent("copy"), scope) != original)
			throw "conditional alias lost its exact child constraint";
		inference.seal([]);
		if (inference.conditionalArrayResult(source, stringArray, null, stringArray, null, index).getSemanticKey() != intArray.getSemanticKey())
			throw "sealed conditional replaced an earlier occurrence";
		if (inference.conditionalArrayResult(ETernary(EBool(true), EArrayDecl([]), peer), incomplete, original, intArray, null, index) != null)
			throw "sealed conditional invented a new occurrence";
		children.push(EInt(1));
		var changedRejected = false;
		try {
			inference.conditionalArrayResult(source, incomplete, original, intArray, null, index);
		} catch (error:String) {
			changedRejected = error == "inferred result source changed during inference";
		}
		if (!changedRejected)
			throw "conditional source fingerprint was not retained";

		final rollbackScope = new TyFunctionEnv("conditional-rollback", [], [], TyType.unknown(), TyType.unknown());
		final rollback = rollbackScope.getInference();
		final allocation:HxExpr = EArrayDecl([]);
		rollback.inferredArray(allocation, array);
		final indexed:HxExpr = EArrayAccess(allocation, EInt(0));
		rollback.recordIndexedResult(indexed, allocation, rollbackScope, index);
		final first:HxExpr = EField(indexed, "first");
		final second:HxExpr = EField(indexed, "second");
		rollback.sourceTerm(first, rollbackScope);
		rollback.sourceTerm(second, rollbackScope);
		if (!rollback.constrain([second], [TyType.fromHintText("String")], rollbackScope, index))
			throw "rollback setup could not constrain its later field";
		final originalTerm = rollback.sourceTerm(allocation, rollbackScope);
		final before = rollback.expressionType(allocation, TyType.unknown(), rollbackScope);
		final wrong = TyType.nominal(array, [
			TyType.anonymous(["first", "second"], [TyType.fromHintText("Int"), TyType.fromHintText("Int")])
		]);
		final conditional:HxExpr = ETernary(EBool(true), allocation, EIdent("complete"));
		if (rollback.conditionalArrayResult(conditional, before, originalTerm, wrong, null, index) != null
			|| !rollback.expressionType(first, TyType.unknown(), rollbackScope).isUnknown()
			|| rollback.sourceTerm(conditional, rollbackScope) != null)
			throw "failed late conditional field committed an earlier child or occurrence";
		final right = TyType.nominal(array, [
			TyType.anonymous(["first", "second"], [TyType.fromHintText("Int"), TyType.fromHintText("String")])
		]);
		if (rollback.conditionalArrayResult(conditional, before, originalTerm, right, null, index) == null
			|| rollback.expressionType(first, TyType.unknown(), rollbackScope).getSemanticKey() != "primitive:Int")
			throw "successful conditional did not solve the original field";

		final declinedScope = new TyFunctionEnv("conditional-declines", [], [], TyType.unknown(), TyType.unknown());
		final declined = declinedScope.getInference();
		final left:HxExpr = EArrayDecl([]);
		final rightEmpty:HxExpr = EArrayDecl([]);
		final leftType = declined.inferredArray(left, array);
		final rightType = declined.inferredArray(rightEmpty, array);
		final leftTerm = declined.sourceTerm(left, declinedScope);
		final record:HxExpr = EAnon(["items", "tag"], [left, EString("fruit")]);
		final recordType = TyType.anonymous(["items", "tag"], [leftType, TyType.fromHintText("String")]);
		final badPeer = TyType.anonymous(["items", "tag"], [intArray, TyType.fromHintText("Int")]);
		if (declined.joinLiteralBranch(record, recordType, badPeer, declinedScope)
			|| !declined.expressionType(left, TyType.unknown(), declinedScope).hasUnknownComponent()
			|| declined.sourceTerm(record, declinedScope) != null)
			throw "incompatible record field committed the empty array or the literal";
		if (declined.conditionalArrayResult(ETernary(EBool(true), left, rightEmpty), leftType, leftTerm, rightType,
			declined.sourceTerm(rightEmpty, declinedScope), index) != null
			|| declined.conditionalArrayResult(ETernary(EBool(true), left, peer), leftType, leftTerm, TyType.nullable(TyType.fromHintText("Int")), null,
				index) != null)
			throw "unsupported conditional gained inferred Array permission";
		final candidate = declinedScope.copyForInference();
		final nullable = TyType.nullable(intArray);
		final selection:HxExpr = ETernary(EBool(true), left, peer);
		final joined = candidate.getInference().conditionalArrayResult(selection, leftType, leftTerm, nullable, TyInferenceSolver.fromType(nullable), index);
		if (joined == null
			|| joined.getSemanticKey() != nullable.getSemanticKey()
			|| candidate.getInference().expressionType(left, leftType, candidate).getSemanticKey() != intArray.getSemanticKey()
			|| !declined.expressionType(left, TyType.unknown(), declinedScope).hasUnknownComponent())
			throw "speculative conditional leaked its child solution";
		candidate.getInference().seal([]);
		if (candidate.getInference().expressionType(selection, leftType, candidate).getSemanticKey() != nullable.getSemanticKey())
			throw "replay lost the conditional's nullable wrapper";
		final fixed:HxExpr = EArrayDecl([]);
		declined.contextualCollection(fixed, intArray);
		if (declined.conditionalArrayResult(ETernary(EBool(true), left, fixed), leftType, leftTerm, stringArray, declined.sourceTerm(fixed, declinedScope),
			index) != null)
			throw "stale complete peer supplied conditional permission";
		if (!declined.constrain([left], [intArray], declinedScope, index)
			|| declined.conditionalArrayResult(ETernary(EBool(true), left, fixed), leftType, leftTerm, intArray, declined.sourceTerm(fixed, declinedScope),
				index) != null)
			throw "stale incomplete preview supplied conditional permission";
		final knownUnknown:HxExpr = EArrayDecl([]);
		final unknownArray = TyType.nominal(array, [TyType.unknown()]);
		declined.contextualCollection(knownUnknown, unknownArray);
		final missingVariable:HxExpr = ETernary(EBool(true), knownUnknown, fixed);
		if (declined.conditionalArrayResult(missingVariable, unknownArray, declined.sourceTerm(knownUnknown, declinedScope), intArray,
			declined.sourceTerm(fixed, declinedScope), index) != null
			|| declined.sourceTerm(missingVariable, declinedScope) != null)
			throw "a display-only Unknown gained a new inference variable";
		Sys.println("CONDITIONAL_ARRAY_INFERENCE:PASS occurrence_transaction_replay");
	}

	/** Check selected values, once-only condition effects and the unselected abrupt branch in real generated JavaScript. */
	static function checkRuntime():Void {
		final root = JsRuntimeFixture.reserveOutput();
		final path = root + "/Main.hx";
		final source = 'class Main{static var events="";static function condition(value:Bool):Bool{events+="c";return value;}'
			+ 'static function peer():Array<Int>{events+="p";return [7];}static function main():Void{'
			+ 'var first=condition(true)?[]:peer();first.push(3);var second=condition(false)?[]:peer();trace(first[0]);trace(second[0]);'
			+ 'var third=if(condition(false)) [] else peer();trace(third[0]);'
			+ 'try{var stopped=condition(true)?throw "stop":peer();trace(stopped);}catch(error:String){events+="x";}trace(events);}}';
		sys.io.File.saveContent(path, source);
		upstream(root, true);
		final expected = "3\n7\n7\nccpcpcx\n";
		M14Stage3RuntimeFixture.observe({
			command: "node",
			arguments: [root + "/upstream.js"],
			expected: expected.split("\n")
				.filter(line -> line.length > 0)
				.map(line -> path + ":1: " + line + "\n")
				.join("")});
		final typed = M14Stage3RuntimeFixture.typeMain({source: source, path: path, root: root});
		JsRuntimeFixture.assertRuntime(typed, "Main", expected);
		Sys.println("CONDITIONAL_ARRAY_INFERENCE:PASS generated_runtime");
	}

	static function upstream(root:String, accepted:Bool):Void {
		final process = new sys.io.Process("node_modules/.bin/haxe", ["-cp", root, "-main", "Main", "-js", root + "/upstream.js"]);
		final stdout = process.stdout.readAll().toString();
		final stderr = process.stderr.readAll().toString();
		final code = process.exitCode();
		process.close();
		if ((code == 0) != accepted)
			throw "upstream conditional acceptance differs: " + stdout + stderr;
	}
}
