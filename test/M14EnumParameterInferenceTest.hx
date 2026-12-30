/** Enum defaults and constructor patterns retain their declared enum and shared payload constraints. */
class M14EnumParameterInferenceTest {
	/** Each callable shares one payload between its default, omitted results and later arguments. */
	static function enumDefaults():Void {
		final prefix = 'enum Cargo<P> { Vacant; Loaded(part:P); }
			class Main {
				static function select(piece = Vacant) return piece;
				static function pair<K>(left:K, right:K) return left == right;
				static function main() {
					var pick = function(piece = Vacant) return piece;
				';
		final checks = 'trace(pair(select(), Vacant)); trace(pair(Vacant, pick()));';
		final bind = 'var n:Cargo<Int> = select(); var s:Cargo<String> = pick();';
		final specialized = checks + bind + 'select(Loaded(17)); pick(Loaded("wire"));';
		final forms = [
			checks + 'pair(pick(), Vacant); pair(Vacant, select());',
			'select(Vacant); pick(Vacant);' + checks,
			specialized
		];
		final conflicts = [
			'pair(select(), 81);',
			'pair(pick(), true);',
			bind + 'select(Loaded("wire"));',
			bind + 'pick(Loaded(17));',
			bind + 'var other:Cargo<String> = select();',
			bind + 'var other:Cargo<Int> = pick();',
			'pair(select(), pick());' + bind,
			'var copy = select(); var fixed:Cargo<Int> = copy; select(Loaded("wire"));',
			'pick(Loaded(17)); var wrong:Cargo<String> = pick();'
		];
		for (tail in forms.concat(conflicts)) {
			final valid = forms.indexOf(tail) >= 0;
			final module = new ResolvedModule("Main", "Main.hx", ParserStage.parse(prefix + (valid ? tail : checks + tail) + '}}', "Main.hx"));
			final index = TyperIndex.build([module]);
			final typed = try {
				TyperStage.typeResolvedModule(module, index);
			} catch (error:TyperError) {
				final text = error.getMessage();
				if (valid || (text.indexOf("No compatible") < 0 && text.indexOf("not compatible") < 0 && text.indexOf("conflict") < 0))
					throw error;
				continue;
			}
			if (!valid)
				throw "enum default lost its payload constraint: " + tail;
			final owner = index.getByFullName("Main");
			final method = index.getMethodBodyResults().signature(owner.declarationForSignature(owner.staticMethod("select")));
			var closure:Null<TyType> = null;
			for (cls in typed.getTypedClasses())
				for (fn in cls.getFunctions())
					for (local in fn.getEnvironment().getLocals())
						if (local.getName() == "pick")
							closure = local.getType();
			final left = method.getReturnType();
			if (closure == null)
				throw "missing local callable";
			final right = closure.getFunctionReturn();
			if (left.hasUnknownComponent()
				|| right.hasUnknownComponent()
				|| left.getSemanticKey() != method.getArgs()[0].getSemanticKey()
				|| right.getSemanticKey() != closure.getFunctionArguments()[0].getSemanticKey()
				|| left.getSemanticKey() == right.getSemanticKey())
				throw "enum input and return identities were lost or shared between callables";
			if (tail == specialized) {
				if (left.getSemanticKey() != "nominal:Main.Cargo<primitive:Int>"
					|| right.getSemanticKey() != "nominal:Main.Cargo<primitive:String>")
					throw "later uses failed to specialize both signatures";
			} else if (!left.hasOpenMethodParameter() || !right.hasOpenMethodParameter())
				throw "comparison prematurely fixed an enum payload";
			JsRuntimeFixture.assertRuntime(typed, "Main", "true\ntrue\n");
		}
	}

	/** Exercise both body inference and sealed call publication. Only a typing diagnostic counts as a rejection. */
	static function check(methods:String, body:String, valid:Bool, ?types:String):Void {
		final source = (types ?? 'enum Cargo<P> { Vacant; Loaded(part:P); }')
			+ ' class Main { '
			+ methods
			+ ' static function main() { '
			+ body
			+ ' } }';
		final module = new ResolvedModule("Main", "Main.hx", ParserStage.parse(source, "Main.hx"));
		final index = TyperIndex.build([module]);
		try {
			TyperStage.typeResolvedModule(module, index);
		} catch (error:TyperError) {
			final message = error.getMessage();
			if (valid || !Lambda.exists([
				"No compatible",
				"not compatible",
				"conflict",
				" should be ",
				"Call argument compatibility is not yet supported: Float to R",
				"Constraint check failure"
			], part -> message.indexOf(part) >= 0))
				throw error;
			return;
		}
		if (!valid)
			throw "accepted conflicting enum payloads in " + source;
	}

	static function methodDefaults():Void {
		final select = 'static function select(piece = Vacant) return piece;';
		final hint = 'static function select(piece = Vacant):Cargo<Int> return piece;';
		final branches = 'static function select(b:Bool, piece = Vacant) { if (b) return Vacant; return piece; }';
		for (entry in [
			{method: 'static function log(piece = Vacant):Void {}', call: 'log('},
			{method: 'static function sink(piece = Vacant) {}', call: 'sink('},
			{method: 'static function isVacant(piece = Vacant):Bool return piece == Vacant;', call: 'isVacant('},
			{method: 'public function new(piece = Vacant) {}', call: 'new Main('},
			{method: hint, call: 'select('},
			{method: branches, call: 'select(true, '}
		]) {
			final first = entry.call + 'Loaded(17));';
			check(entry.method, first, true);
			check(entry.method, first + entry.call + 'Loaded("wire"));', false);
		}
		check(hint, 'select(Loaded("wire"));', false);
		check(hint, 'var x:Cargo<String> = select();', false);
		check('public function new(piece = Vacant) {}', 'new Main(17);', false);
		check(branches, 'var a:Cargo<Int> = select(false); var b:Cargo<Int> = select(false);', true);
		check(branches, 'var a:Cargo<Int> = select(false); var b:Cargo<String> = select(false);', false);
		final first = 'static function first(a = Vacant, b = Vacant) return a;';
		check(first, 'first(Vacant, Loaded(17)); var a:Cargo<String> = first();', true);
		check(first, 'first(Vacant, Loaded(17)); first(Vacant, Loaded("wire"));', false);
		check(select, 'var f = select; var a:Cargo<Int> = f(); f(Loaded(17));', true);
		check(select, 'var f = select; f(Loaded(17)); select(Loaded("wire"));', false);
		check(select, 'var f = select; var a:Cargo<Int> = f(); f(Loaded("wire"));', false);
		check(select, 'select(Vacant);', true);
		check(select, 'select(Loaded(Vacant));', true);
		check(select, 'select(Loaded(Vacant)); select(Loaded(17));', false);
		final split = select + 'static function a() {select(Loaded(Vacant));} static function b() {';
		check(split + 'var x:Cargo<Cargo<Int>> = select();}', 'a(); b();', true);
		check(split + 'var x:Cargo<Int> = select();}', 'a(); b();', false);
		for (name in ["P", "Q"])
			check(select + 'static function make<' + name + '>():Cargo<' + name + '> return Vacant;', 'select(make());', true);

		// Stock rejects a constructor call as a nonconstant default. Isolate the nested
		// inference contract here and also check the legal local initializer.
		final nested = 'static function getNested(x = Loaded(Vacant)) return x;';
		check(nested, 'getNested(Loaded(Loaded(1)));', true);
		check(nested, 'var a:Cargo<Cargo<Int>> = getNested();', true);
		check(nested, 'var a:Cargo<Cargo<Int>> = getNested(); getNested(Loaded(Loaded("wire")));', false);
		check('', 'var x = Loaded(Vacant); x = Loaded(Loaded(1)); var a:Cargo<Cargo<Int>> = x;', true);

		final id = new TyTypeParameterId("owner", 0, "P");
		final a = TyType.openMethodParameter(new TyOpenMethodParameterId("a", 0, id));
		final b = TyType.openMethodParameter(new TyOpenMethodParameterId("b", 0, id));
		if (@:privateAccess TyperStage.overloadArgScore(a, b, [], null) >= 0)
			throw "separate open parameters matched by spelling";
	}

	/** An empty argument must retain the selected declaration even without a concrete payload. */
	static function constructorDefaults():Void {
		final cargo = 'enum Cargo<P> { Vacant; Loaded(part:P); }';
		final box = cargo + 'class Box<T> { public function new(x:T, piece = Vacant) {} }';
		check('', 'new Box(1, Loaded(17));', true, box);
		check('', 'new Box(1, Loaded(17)); new Box(2, Loaded("wire"));', false, box);
		final source = box
			+ 'class Parent { public function new(piece = Vacant) {} }
			class Main extends Parent {
				public function new(piece = Vacant) { super(Vacant); }
				static function main() { new Main(Vacant); new Box(1, Vacant); }
			}';
		final module = new ResolvedModule("Main", "Main.hx", ParserStage.parse(source, "Main.hx"));
		final typed = TyperStage.typeResolvedModule(module, TyperIndex.build([module]));
		final owners = [];
		for (cls in typed.getTypedClasses())
			for (fn in cls.getFunctions())
				for (statement in fn.getBody().getStatements())
					for (node in statement.getExpressions()) {
						if (node.getTag() != NewValue && !(node.getTag() == Call && node.getExpressions()[0].getTag() == SuperValue))
							continue;
						final application = node.getConstructorApplication();
						if (application == null)
							throw "missing constructor application on " + node.getTag();
						owners.push(application.getDeclaration().getOwner().getCanonicalName());
					}
		if (owners.length != 3 || !owners.contains("Main") || !owners.contains("Main.Parent") || !owners.contains("Main.Box"))
			throw "expected both new and super constructor applications";
	}

	static function nullableDefaultResult():Void {
		final select = 'static function select(b:Bool, piece = Vacant) { if (b) return null; return piece; }';
		final bind = 'var chosen:Null<Cargo<Int>> = select(false);';
		for (body in ['select(true);', bind]) {
			final source = 'enum Cargo<P> { Vacant; Loaded(part:P); } class Main { ' + select + ' static function main() { ' + body + ' } }';
			final module = new ResolvedModule("Main", "Main.hx", ParserStage.parse(source, "Main.hx"));
			final index = TyperIndex.build([module]);
			TyperStage.typeResolvedModule(module, index);
			final owner = index.getByFullName("Main");
			final method = index.getMethodBodyResults().signature(owner.declarationForSignature(owner.staticMethod("select")));
			final result = method.getReturnType();
			if (!result.isNullable()
				|| result.unwrapNull().getSemanticKey() != method.getArgs()[1].getSemanticKey()
				|| (body == bind ? result.unwrapNull().getSemanticKey() != "nominal:Main.Cargo<primitive:Int>" : !result.hasOpenMethodParameter()))
				throw "nullable enum result lost its payload or null branch: " + result.getSemanticKey();
		}
		check(select, bind + 'select(true, Loaded("wire"));', false);
	}

	/** Rest alignment must keep the closure's original payload term until the caller seals it. */
	static function restDefault():Void {
		final source = 'enum Cargo<P> { Vacant; Loaded(part:P); }
			class Main { static function main() {
				var pick = function(piece = Vacant, ...rest:Int) return piece;
				pick();
				pick(Loaded(17), 3, 9);
				var chosen:Cargo<Int> = pick();
			} }';
		final module = new ResolvedModule("Main", "Main.hx", ParserStage.parse(source, "Main.hx"));
		final rest = new ResolvedModule("haxe.Rest", "haxe/Rest.hx", ParserStage.parse("package haxe; abstract Rest<T>(Array<T>) {}", "haxe/Rest.hx"));
		TyperStage.typeResolvedModule(module, TyperIndex.build([module, rest]));
	}

	static function sharedDefaults():Void {
		final either = 'enum Either<L,R> { Neither; Left(l:L); Right(r:R); }';
		final callers = 'static function select(e = Neither) return e; static function callerA() {select(Left(1));} static function callerB() {select(';
		check(callers + 'Right("ok"));}', 'callerA(); callerB();', true, either);
		check(callers + 'Left("bad"));}', 'callerA(); callerB();', false, either);
		final select = 'static function select(piece = Vacant) return piece;';
		final generic = select + 'static function callerA<T>(x:T) { select(Loaded(x)); }';
		check(generic, 'callerA(1); callerA("s");', true);
		for (type in ["String", "Int"])
			check(generic, 'callerA(1); var b:Cargo<' + type + '> = select();', false);
		final pair = 'static function pair<K>(l:K,r:K) return l == r;';
		final closure = 'var pick = function(piece = Vacant) return piece; ';
		for (pick in [
			closure,
			'var pick = (piece = Vacant) -> piece; ',
			'var pick = function(?piece = Vacant) return piece; ',
			'function pick(piece = Vacant) return piece; '
		]) {
			check('', pick + 'pick(Loaded(17));', true);
			check('', pick + 'pick(Loaded(17)); pick(Loaded("wire"));', false);
			check(pair, pick + StringTools.replace(pick, "pick", "other") + 'pair(pick(),other()); var a:Cargo<Int> = pick(); var b:Cargo<String> = other();',
				false);
		}
		final trailing = 'var pick = function(tag:String, piece = Vacant, flag = true) return piece; pick("a", Loaded(17));';
		final skip = 'var pick = function(piece = Vacant, n:Int) return piece; pick(10); pick(Loaded(17),10);';
		check('', trailing, true);
		check('', trailing + 'pick("a", Loaded("wire"));', false);
		check('', skip, true);
		check('', skip + 'pick(Loaded("wire"),10);', false);
		final alias = 'enum Cargo<P> { Vacant; Loaded(part:P); } typedef Box<P> = Cargo<P>;';
		for (type in ["Int", "String"]) {
			final bind = 'var n:Cargo<Int> = select(); var s:Cargo<' + type + '> = pick();';
			check(select + pair, closure + 'pair({x: select()}, {x: pick()});' + bind, type == "Int", alias);
			check(select
				+ pair
				+ 'static function wrap<P>(x:Cargo<P>):Box<P> return x;', closure
				+ 'pair(wrap(select()),wrap(pick()));'
				+ bind,
				type == "Int", alias);
		}
		final mixed = 'class Base {} class SubBase extends Base {} enum Mixed<A, B:Base> { Empty; }';
		for (value in ['Empty', 'a']) {
			final local = value == 'a' ? 'var a = Empty;' : '';
			check('', local + 'var x:Mixed<Int,SubBase> = ' + value + ';', true, mixed);
			check('', local + 'var x:Mixed<Int,String> = ' + value + ';', false, mixed);
		}
		final fixed = 'static function fixed<R>():Either<Int,R> return Neither;';
		check(fixed, 'var a:Either<Int,String> = fixed();', true, either);
		check(fixed, 'var a:Either<String,String> = fixed();', false, either);
	}

	/** A constructor fixes only its own case's result. Replay keeps concrete arms and a generic join. */
	static function branchResults():Void {
		final types = 'enum Dial<R> { Metric:Dial<Float>; Flag:Dial<Bool>; Gauge(scale:Float):Dial<Float>; }
			enum Tray<V> { Empty; Full(value:V); }
			enum Patch<A,B> { First(item:B):Patch<Float,B>; Last(item:B):Patch<Bool,B>; }';
		final source = types
			+ 'class Main {
			static function read<R>(d:Dial<R>):Tray<R> return switch d {
				case Metric: Full(3.5); case Flag: Full(true); case Gauge(k): Full(k * 2.0);
			};
			static function rev<R>(d:Dial<R>,p:Bool):Tray<R> return switch d {
				case Flag: p ? Full(false) : Empty;
				case Metric: if (p) { Full(5.5); } else Empty;
				case Gauge(k): Full(k);
			};
			static function block<R>(d:Dial<R>,p:Bool):Tray<R> {
				switch d {
					case Metric: if (p) {return Full(2.5);} else return Empty;
					case Flag: return switch p {case true: Full(true); case false: Empty;};
					case Gauge(k): return Full(k);
				}
			}
			static function pair<R,S>(d:Patch<R,S>,s:S):Tray<R> return switch d {
				case First(v): var x:S = v; Full(7.5); case Last(v): var y:S = s; Full(false);
			};
			static function alt<R>(d:Dial<R>):Tray<R> return switch d {
				case Metric | Gauge(_): Full(4.5); case Flag: Empty;
			};
			static function show<V>(t:Tray<V>):String return switch t {case Empty: "void"; case Full(v): "" + v;};
			static function main() {
				trace(show(read(Metric))); trace(show(read(Flag))); trace(show(read(Gauge(3.25))));
				trace(show(rev(Flag,true))); trace(show(rev(Metric,false))); trace(show(rev(Metric,true)));
				trace(show(block(Flag,true))); trace(show(block(Metric,true))); trace(show(pair(First("tag"),"ok")));
				trace(show(alt(Gauge(2.5))));
			}
		}';
		final module = new ResolvedModule("Main", "Main.hx", ParserStage.parse(source, "Main.hx"));
		final typed = TyperStage.typeResolvedModule(module, TyperIndex.build([module]));
		var checked = false;
		for (owner in typed.getTypedClasses())
			for (fn in owner.getFunctions())
				if (HxFunctionDecl.getName(fn.getSourceDeclaration()) == "read") {
					final value = fn.getBody().getStatements()[0].getExpressions()[0];
					final declared = fn.getEnvironment().getReturnType();
					if (value.getTag() != SwitchExpr
						|| !declared.hasTypeParameter()
						|| value.getType().getSemanticKey() != declared.getSemanticKey())
						throw "lost generic switch result";
					final arms = value.getExpressions().slice(1);
					for (i in 0...3)
						if (arms[i].getType().getSemanticKey() != "nominal:Main.Tray<primitive:" + (i == 1 ? "Bool" : "Float") + ">")
							throw "wrong replayed case " + arms[i].getType().getSemanticKey();
					checked = true;
				}
		if (!checked)
			throw "missing reader";
		JsRuntimeFixture.assertRuntime(typed, "Main", "3.5\ntrue\n6.5\nfalse\nvoid\n5.5\ntrue\n2.5\n7.5\n4.5\n");
		final reader = 'static function read<R>(d:Dial<R>):Tray<R> ';
		check(reader + 'return switch d {case Flag: if (true) return Full(true); Empty; case _: Empty;};', '', true, types);
		check('static function keep<R>(d:Dial<R>,r:R):Tray<R> return switch d {case Flag: Full(r); case _: Empty;};', '', true, types);
		check('static function drop<R,S>(d:Dial<R>,s:S):Tray<R> return switch d {case Flag: Full(s); case _: Empty;};', '', false, types);
		for (arms in [
			'case Flag: if (true) return Full(3.5); Empty; case _: Empty;',
			'case Flag: true ? Full(42) : Empty; case _: Empty;',
			'case Metric | Flag: Empty; case _: Empty;',
			'case Metric: Full(3.5); case Flag: Full(42); case _: Empty;',
			'case Metric: Full(3.5); case Flag: Full(3.5); case _: Empty;',
			'case Flag: Full(true); case Metric: Full(true); case _: Empty;',
			'case Metric | Flag: Full(3.5); case _: Empty;',
			'case Gauge(_): Empty; default: Full(3.5);',
			'case Flag: Empty; case _: Full(3.5);'
		])
			check(reader + 'return switch d {' + arms + '};', '', false, types);
		check(reader + '{switch d {case Metric: return Full(3.5); case _: } return Full(3.5);}', '', false, types);
		check('static function bad<R,S>(d:Patch<R,S>):Tray<S> return switch d {case First(v): Full(3.5); case Last(v): Empty;};', '', false, types);
	}

	/** Constructor equations accumulate in pattern order, including across alternatives and tuple elements. */
	static function caseEquations():Void {
		final types = 'enum Dial<R> { Open(item:R); Metric:Dial<Float>; Flag:Dial<Bool>; Carry(item:R):Dial<Float>; }
			enum Tray<V> { Empty; Full(value:V); }';
		check('static function test<R>(p:Patch<R,String>):Void switch p {case OnlyIntFloat: trace(1);}', '', false,
			'enum Patch<A,B> { OnlyIntFloat:Patch<Int,Float>; }');
		check('static function test(d:Dial<Bool>):Void switch d {case Metric: trace(1); case _:}', '', false, types);
		check('static function test<T>(d:Part<Crate<T>>):Void switch d {case Seal(_): trace(1);}', '', false,
			'class Crate<K> {} enum Part<T> { Seal(item:T):Part<Crate<T>>; }');
		final reader = 'static function read<R>(d:Dial<R>):Tray<R> return switch ';
		for (pattern in ['Open(_) | Metric', 'Metric | Open(_)'])
			check(reader + 'd {case ' + pattern + ': Full(3.5); case _: Empty;};', '', true, types);
		for (pattern in ['Metric | Flag', 'Open(_) | Metric | Flag'])
			check(reader + 'd {case ' + pattern + ': Empty; case _: Empty;};', '', false, types);
		final witness = 'enum Eq<A,B> { Refl:Eq<A,A>; }';
		check('static function read<R,S>(w:Eq<R,S>,s:S):S return switch w {case Refl: s;};', '', true, witness);
		check('static function read<R,S>(w:Eq<R,S>,s:S):R return switch w {case Refl: s;};', '', false, witness);
		for (value in ['3.5', 'true']) {
			final valid = value == '3.5';
			check('static function read<R>(w:Wrap<Array<R>>):R return switch w {case Bundle: $value;};', '', valid,
				'enum Wrap<A> { Bundle:Wrap<Array<Float>>; }');
			check('static function read<R>(w:Eq<R,Float>):R return switch w {case Refl: $value;};', '', valid, witness);
			check('static function read<R>(d:Tray<Dial<R>>):Tray<R> return switch d {case Full(Metric): Full($value); case _: Empty;};', '', valid, types);
			check(reader + '[d,true] {case [Metric,true]: Full($value); case _: Empty;};', '', valid, types);
			final tag = valid ? 'Metric' : 'Flag';
			check('static function read<R,S>(w:Eq<R,S>,d:Dial<S>,r:R):R return switch [w,d] {case [Refl,$tag]: 3.5; case _: r;};', '', valid, types + witness);
			for (call in ['accept', 'cb'])
				check('static function read<R>(d:Dial<R>,cb:R->Void):Void {function accept(r:R):Void cb(r); switch d {case Metric: $call($value); case _:}}',
					'', valid, types);
			check('static function read<R>(d:Dial<R>):Tray<R> {var out:Tray<R> = Empty; switch d {case Metric: out = Full($value); case _:} return out;}', '',
				valid, types);
		}
		final extractor = 'static function read<R>(d:Dial<R>,cb:R->Bool):Void switch [d,d] {case ';
		for (pattern in ['[cb(3.5) => true, Metric]', '[Metric, cb(3.5) => true]', '[Metric, cb(true) => true]'])
			check(extractor + pattern + ': trace(1); case _:}', '', pattern == '[Metric, cb(3.5) => true]', types);
		// Stock 4.3.7 refines method locals, but the class receiver still has its declaration type.
		for (expr in ['this.value', 'value', 'r', '3.5', 'true', 'get()', 'this.get()'])
			check('', '', expr == 'r' || expr == '3.5', types
				+ 'class Box<R> {var value:R; function get():R return value;
				function read(d:Dial<R>,r:R):R return switch d {case Metric: $expr; case _: r;};}');
		final source = types
			+ 'class Main {
			static function read<R>(d:Dial<R>,cb:R->Void):Tray<R> {
				function accept(r:R):Void cb(r);
				var out:Tray<R> = Empty;
				switch d {
					case Metric:
						out = Full(3.5); accept(3.5); cb(4.5);
						var f = function():Array<R> {return [];};
					case Carry(v): var n:Float = v;
					case _:
				}
				return out;
			}
			static function main() read(Metric,(v:Float) -> trace(v));
		}';
		final module = new ResolvedModule("Main", "Main.hx", ParserStage.parse(source, "Main.hx"));
		final array = new ResolvedModule("Array", "Array.hx", ParserStage.parse("class Array<T> {}", "Array.hx"));
		final typed = TyperStage.typeResolvedModule(module, TyperIndex.build([module, array]));
		var found = false;
		for (owner in typed.getTypedClasses())
			for (fn in owner.getFunctions())
				for (local in fn.getEnvironment().getLocals())
					if (local.getName() == "v" && local.toBinding().getType().getSemanticKey() == "primitive:Float")
						found = true;
		if (!found)
			throw "constructor payload lost its refined binding";
		JsRuntimeFixture.assertRuntime(typed, "Main", "3.5\n4.5\n");
	}

	/** An implicit conversion belongs to the selected arm or the early return, exactly once. */
	static function convertedResults():Void {
		final source = 'abstract Wrapped(Int) {
				public function new(i:Int) this=i;
				@:from public static function fromInt(i:Int):Wrapped {trace(i); return new Wrapped(i+10);}
				public function get():Int return this;
			}
			enum Mark<T> { Wrap:Mark<Wrapped>; }
			class Main {
				static function arm<R>(d:Mark<R>):R return switch d {case Wrap: 7;};
				static function early<R>(d:Mark<R>):R return switch d {case Wrap: if (true) return 8; 9;};
				static function main() {trace(arm(Wrap).get()); trace(early(Wrap).get());}
			}';
		final module = new ResolvedModule("Main", "Main.hx", ParserStage.parse(source, "Main.hx"));
		JsRuntimeFixture.assertRuntime(TyperStage.typeResolvedModule(module, TyperIndex.build([module])), "Main", "7\n17\n8\n18\n");
	}

	static function main():Void {
		caseEquations();
		convertedResults();
		branchResults();
		final parts = 'class Crate<K> {} enum Part<Code> { Seal<A>(item:A):Part<Crate<A>>; }';
		final apply = 'static function apply<B>(p:Part<Crate<B>>, finish:B->Int):Int {
			return switch p { case Seal(content): finish(content); }
		}';
		final part = 'final part:Part<Crate<String>> = Seal("aloe");';
		check(apply, part + 'trace(apply(part, (word:String) -> word.length));', true, parts);
		check(apply, part + 'trace(apply(part, (amount:Int) -> amount + 9));', false, parts);
		check('static function read(word:String):Int return word.length;
		static function apply(p:Part<Crate<String>>):Int {
			return switch p { case Seal(content): read(content); }
		}', "", false, 'class Crate<K> {} enum Part<T> { Seal(item:T):Part<Crate<T>>; }');
		constructorDefaults();
		nullableDefaultResult();
		restDefault();
		methodDefaults();
		sharedDefaults();
		enumDefaults();
		for (entry in [
			{name: "explicit", hint: ":Node", body: "return switch(node) { case Leaf(value): value; case Nest(child): read(child); };"},
			{name: "inferred", hint: "", body: "return switch(node) { case Leaf(value): value; case Nest(child): read(child); };"},
			{name: "statement", hint: "", body: "switch(node) { case Leaf(value): return value; case Nest(child): return read(child); }"},
			{name: "qualified", hint: "", body: "return switch(node) { case Node.Leaf(value): value; case Node.Nest(child): read(child); };"}
		]) {
			final root = ".tmp/enum_parameter_inference_" + entry.name;
			final source = "enum Node { Leaf(value:Int); Nest(child:Node); } class Main { static function read(node"
				+ entry.hint
				+ "):Int { "
				+ entry.body
				+ " } static function main():Void { if(read(Nest(Leaf(7))) != 7) throw 'wrong enum result'; } }";
			sys.FileSystem.createDirectory(root);
			sys.io.File.saveContent(root + "/Main.hx", source);
			final upstream = new sys.io.Process("node_modules/.bin/haxe", ["-cp", root, "-main", "Main", "--interp"]);
			final stdout = upstream.stdout.readAll().toString();
			final stderr = upstream.stderr.readAll().toString();
			final code = upstream.exitCode();
			upstream.close();
			if (code != 0 || stdout != "")
				throw "upstream enum parameter failed: " + stdout + stderr;
			final module = new ResolvedModule("Main", root + "/Main.hx", ParserStage.parse(source, root + "/Main.hx"));
			final index = TyperIndex.build([module]);
			final typed = TyperStage.typeResolvedModule(module, index);
			var found = false;
			for (cls in typed.getTypedClasses())
				for (fn in cls.getFunctions()) {
					if (HxFunctionDecl.getName(fn.getSourceDeclaration()) != "read")
						continue;
					found = true;
					if (fn.getEnvironment().getParams()[0].getType().getSemanticKey() != "nominal:Main.Node"
						|| index.getMethodBodyResults().signature(fn.getDeclaration()).getArgs()[0].getSemanticKey() != "nominal:Main.Node")
						throw "enum parameter was not published: " + entry.name;
					final sourceHint = HxFunctionArg.getTypeHint(HxFunctionDecl.getArgs(fn.getSourceDeclaration())[0]);
					if (entry.hint == "" && sourceHint != null && sourceHint != "")
						throw "enum inference changed the source annotation";
					final revision = CompilerTypedTreeRevision.functionBody(fn);
					typed.getBackendDeclaration();
					if (revision != CompilerTypedTreeRevision.functionBody(fn))
						throw "enum projection changed the typed body";
				}
			if (!found)
				throw "missing read declaration";
			JsRuntimeFixture.assertRuntime(typed, "Main", "");
			Sys.println("ENUM_PARAMETER_INFERENCE:PASS " + entry.name);
		}
	}
}
