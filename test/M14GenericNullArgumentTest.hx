import hxhx.Stage1Compiler.Stage1Args;
import hxhx.Stage3SetupSupport;

/** A null operand leaves a fresh generic element open for its destination and subsequent writes. */
class M14GenericNullArgumentTest {
	static final local = 'function nest<E>(item:E):Array<E> return [item]; ';
	static final both = 'function join<E>(a:E,b:E):Array<E> return [a,b]; ';

	static final members = 'static function wrap<V>(v:V):Array<V> return [v]; static function combine<T>(x:T,y:T):Array<T> return [x,y];'
		+ 'static function examine<T>(items:Iterable<T>, guess:T):Void {}'
		+ 'static function id<T>(x:T):T return x; static function apply<A,B>(seed:A,f:Array<A>->B):B return f([seed]);'
		+ 'static function checkPair<T>(a:T,b:T) {} static function unbox<T>(x:{value:T},y:T):Array<T> return [x.value,y];';
	static final extra = 'class Pocket<K> { public var key:K; public function new(k:K) key=k; public function store<V>(v:V):Array<V> return [v]; }'
		+ 'typedef Box<T> = { value:T } class Base<T> { public function new() {} } class Sub<T> extends Base<T> {}'
		+ 'class BoundedPocket<K:String> { public function new(k:K) {} } abstract Meter(Int) from Int {}'
		+ 'class Optional<K> { public var key:K; public function new(?k:K) key=k; }'
		+ 'class Wrapped<K> { public var key:K; public function new(k:Null<K>) key=k; }';

	static function type(body:String, target:String):TypedModule {
		final source = 'class Main { $members static function main():Void { $body } } $extra';
		final module = new ResolvedModule("Main", "Main.hx", ParserStage.parse(source, "Main.hx"));
		final index = TyperIndex.buildHeaders([module]);
		final root = Stage1Args.getStandardLibraryRoot(Stage1Args.parse(["-main", "Main"], true) ?? throw "missing standard library");
		final paths = Stage3SetupSupport.projectClassPaths({
			explicitPaths: [],
			libraries: [],
			cwd: Sys.getCwd(),
			standardRoot: root,
			targetDefine: target
		});
		final loader = new ModuleLoader(paths, Stage3SetupSupport.buildDefinesMap([], target, target), index);
		loader.markResolvedAlready([module]);
		return TyperStage.typeResolvedModule(module, index, loader, true);
	}

	static function reject(body:String, target:String, message:String):Void {
		try {
			type(body, target);
		} catch (error:TyperError) {
			if (error.message.indexOf(message) < 0)
				throw error;
			return;
		}
		throw 'accepted $body on $target';
	}

	/** The published input and return element must agree, even when no use closes the binder. */
	static function checkBinding(typed:TypedModule, open:Bool):Void {
		var found = false;
		function visit(node:TypedExpr):Void {
			for (child in node.getExpressions())
				visit(child);
			final binding:TyCallArgumentBinding = node.getArgumentBinding() ?? return;
			if (binding.getOperandTypes().length != 1 || !binding.getOperandTypes()[0].isNullLiteral())
				return;
			final signature = binding.getFunctionType();
			final input = signature.getFunctionArguments()[0];
			final result:TyType = signature.getFunctionReturn() ?? throw "missing generic result";
			final output = result.getTypeArguments()[0];
			if (signature.hasUnknownComponent()
				|| input.getSemanticKey() != output.getSemanticKey()
				|| !input.isNullable()
				|| (open ? !input.hasOpenMethodParameter() : input.unwrapNull().getSemanticKey() != "primitive:String"))
				throw 'incorrect generic binding ${signature.getSemanticKey()}';
			found = true;
		}
		for (fn in typed.getTypedClasses()[0].getFunctions())
			for (stmt in fn.getBody().getStatements())
				for (expr in stmt.getExpressions())
					visit(expr);
		if (!found)
			throw "missing generic binding";
	}

	static function main():Void {
		final open = local + 'var shelf=nest(null); ';
		final refined = open + 'var alias=shelf; alias.push("ink"); ';
		checkBinding(type(open, "eval"), true);
		checkBinding(type(refined, "eval"), false);
		final capture = 'var calls=0; function stash<V>(v:V):Array<V> { calls++; return [v]; } ';
		final split = 'function separate<A,B>(unused:A,item:B):Array<B> return [item]; ';
		final runtime = refined
			+ capture
			+ both
			+ split
			+ 'var a=stash(null); var b=nest; var c=b(null); var d=new Pocket(null); '
			+ 'Sys.println(shelf[0]==null); Sys.println(shelf[1]); Sys.println(calls); Sys.println(a[0]==null); '
			+ 'Sys.println(c[0]==null); Sys.println(d.key==null); Sys.println(d.store(null)[0]==null); '
			+ 'Sys.println(wrap(null)[0]==null); Sys.println(join(null,7)[1]); Sys.println(separate(null,"tea")[0]);';
		JsRuntimeFixture.assertRuntime(type(runtime, "eval"), "Main", "true\nink\n1\ntrue\ntrue\ntrue\ntrue\ntrue\n7\ntea\n");
		final opt = 'function spare<T>(?x:T):Array<T> return [x]; function fallback<T>(x:T=null):Array<T> return [x]; ';
		final wrappers = opt + 'function explicit<T>(x:Null<T>):Array<T> return [x]; function fromArray<T>(x:Array<T>):Array<T> return x == null ? [] : x; ';
		JsRuntimeFixture.assertRuntime(type(opt + 'Sys.println(spare(null)[0]==null); Sys.println(fallback(null)[0]==null);', "eval"), "Main", "true\ntrue\n");
		final callback = 'var ok=apply(null, items -> { items.push(3); return items[0]==null; });';
		JsRuntimeFixture.assertRuntime(type(callback + 'Sys.println(ok);', "eval"), "Main", "true\n");
		final containers = 'function optArr<T>(?x:Array<T>):Array<T> return x; function wrapNull<T>(x:Null<Array<T>>):Array<T> return x;'
			+ 'function iter<T>(items:Iterable<T>):Array<T> return [for (item in items) item];';
		final take = 'function take<T>(x:{value:Array<T>}):Array<T> return x.value; ';
		for (target in ["eval", "js", "cpp", "hl"]) {
			type(containers + 'var a=optArr([]); a.push(1); var b=optArr([null]); b.push(2); b.push(null); var c=wrapNull([]); c.push(3);', target);
			type(containers + 'var d=iter([]); d.push(4); var e=iter([null]); e.push(5); e.push(null);', target);
			type('function up<T>(b:Base<T>):Base<T> return b; var f=up(new Sub()); var base:Base<String>=f;', target);
			type(take + 'var wide={value:[],tag:1}; var g=take(wide); g.push(6); var h=take({value:[]}); h.push("ink");', target);
			reject(take + 'var g=take({value:[],tag:1});', target, "unexpected object literal field tag");
			type('function take<T>(x:Box<T>,y:T):Array<T> return [x.value,y]; var a=take({value:null},3); a.push(null);', target);
			reject('var a=wrap(null); var it:Iterable<Dynamic>=a; a.push("ink"); a.push(3);', target, "conflicts with generic constructor constraints");
			type('var p=new BoundedPocket(null); var a=new Array(); a.push(null); a.push(3); var check=a[0]==null;', target);
			type('var x=id(null); x=3; var check=x==null; var y:Int=id(null);', target);
			type(callback, target);
			type('var a=unbox({value:null},3); a.push(null);', target);
			type('function take<T>(x:{value:T},y:T):Array<T> return [x.value,y]; var a=take({value:null},3); a.push(null);', target);
			for (call in [
				"explicit(null)",
				"spare(null)",
				"spare()",
				"fromArray(null)",
				"fromArray([null])"
			]) {
				final start = wrappers + 'var a=$call; ';
				reject(start + 'a.push("ink"); a.push(3);', target, "conflicts with generic constructor constraints");
				final writes = start + 'a.push(3); a.push(null);';
				if (call != "fromArray([null])" && (target == "cpp" || target == "hl"))
					reject(writes, target, "On static platforms");
				else
					type(writes, target);
			}
			type(open + 'shelf.push(3); shelf.push(null); var other=nest(null); other.push("ink");', target);
			reject(refined + 'shelf.push(3);', target, "conflicts with generic constructor constraints");
			reject(split + 'var a=separate(null,"tea"); a.push(4);', target, "conflicts with generic constructor constraints");
			type(local + 'var a:Array<String>=nest(null); var b:Array<Null<Int>>=nest(null);', target);
			type(both + 'var a=join(null,3); a.push(null); var b=join(null,"ink");', target);
			type('var a=combine(null,3); a.push(null);', target);
			type('var a=wrap(null); a.push(3); a.push(null);', target);
			type('examine([null],null); var a=wrap(null); var b:Iterable<String>=a;', target);
			type(local + 'var f=nest; var a:Array<String>=f(null);', target);
			type(local + 'function use() return nest(null); var a=use();', target);
			type('var d=new Pocket(null); d.key=3; d.key=null; var a=d.store(null); var b=wrap(null);', target);
			reject('var d=new Pocket(null); d.key="red"; d.key=3;', target, "assigned type");
			reject('var d=new Pocket(null); d.key="red"; var i:Int=d.key;', target, "should be Int");
			reject(refined + 'var i:Int=shelf[0];', target, "Null<String> is not compatible with Int");
			for (bound in ["Int", "String", "{x:Int}"]) {
				final bounded = 'function check<T:$bound>(x:T):Array<T> return [x]; ';
				type(bounded + 'var a=check(null);', target);
				reject(bounded + 'var a=check(false);', target, "Constraint check failure");
			}
			// The destination alone accepts null. Reading a scalar back and
			// comparing it to null is a separate operation on static targets.
			type(local + 'var a:Array<Int>=nest(null); var f=nest; var b:Array<Int>=f(null);', target);
			type('var a:Array<Float>=wrap(null); var b:Array<Bool>=new Pocket(1).store(null); var d:Pocket<Int>=new Pocket(null);', target);
			type(both + 'var a:Array<Int>=join(null,3);', target);
			type(opt + 'var a:Array<Int>=spare(null); var b:Array<Int>=fallback(null);', target);
			type('function choose<T>(v:T,?other:T) return [v,other]; var a=choose(3,null);', target);
			for (body in [
				'var p=new Optional(null); p.key=3; var check=p.key==null;',
				'var p=new Wrapped(null); p.key=3; var check=p.key==null;',
				'var x:Int=id(null); var check=x==null;',
				'checkPair(3,null);',
				'var m:Meter=3; checkPair(m,null);',
				'var m:Meter=3; var check=m==null;',
				'var f:Meter->Array<Meter>=wrap; var a=f(null);',
				local + 'var a:Array<Int>=nest(null); var test=a[0]==null;',
				local + 'var a:Array<Int>=nest(null); a.push(null);',
				local + 'var f=nest; f(3); f(null);',
				'var f:Int->Array<Int>=wrap; var a=f(null);',
				'var a=combine(3,null);',
				'var d=new Pocket<Int>(null);',
				both + 'var a=join(3,null);'
			])
				if (target == "cpp" || target == "hl")
					reject(body, target, "On static platforms");
				else
					type(body, target);
		}
		Sys.println("GENERIC_NULL_ARGUMENT:PASS");
	}
}
