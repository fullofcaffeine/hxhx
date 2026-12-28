import haxe.macro.Expr;
import haxe.macro.Printer;
import haxe.io.Bytes;
import haxe.io.BytesInput;
import haxe.io.BytesBuffer;
import haxe.io.BytesOutput;
import haxe.io.Encoding;
import haxe.io.Eof;
import haxe.io.Input;
import haxe.io.Output;

var sequence = 0;

function tick():Int
	return ++sequence;

interface CorpusNamed {
	function label(?prefix:String):String;
}

interface CorpusEntry extends CorpusNamed {}

class CorpusRoot {
	public static var marker = 17;
}

class CorpusBase extends CorpusRoot implements CorpusEntry {
	public var id:Int;

	public function new(id:Int = 10)
		this.id = id;

	public function label(prefix:String = "hi")
		return prefix + id;
}

@:keep class CorpusRow extends CorpusBase {
	public final first = tick();
	public final second = tick();

	public static var tag = "ready";

	public static function stamp()
		return tag;

	public function new(id:Int = 10)
		super(id);

	override public function label(prefix:String = "hi")
		return super.label(prefix) + first + second;
}

enum CorpusToken {
	Empty;
	Word(s:String, n:Int);
	End;
}

abstract CorpusWords(Array<String>) {
	function new(a:Array<String>)
		this = a;

	@:from public static function split(s:String)
		return new CorpusWords(s.split(","));

	@:to public function text():String
		return this.join("/");

	@:op(A + B) public function append(s:String)
		return new CorpusWords(this.concat([s]));

	@:arrayAccess public function at(index:Int)
		return this[index];
}

extern class CorpusForeign {
	public static function missing():String;
}

typedef CorpusTail = haxe.Rest<Int>;

/** The ordinary application and the compiler both use these macro helpers.
	Their results are computed independently of the interpreted execution. */
class M14MacroTypedExprInterpCorpusModel {
	static function list(...items:Int):String {
		final row = items.append(9).prepend(4);
		final copy = row.toArray();
		copy[0] = 8;
		final first = row.iterator();
		final pairs = row.keyValueIterator();
		var text = row.toString() + "/" + row.length + "/" + row[0] + "/" + first.next() + "/" + pairs.next().value;
		for (key => value in row)
			text += ":" + key + "=" + value;
		return text;
	}

	static function boxes(...rows:Array<Int>):String
		return rows.length + ":" + rows[0][0];

	static function forward(items:CorpusTail):String
		return list(...items);

	/** Eval packs a single converted Rest. JS passes separate operands and spread nodes. */
	public static function variadic():String {
		final a = [2, 5];
		final rest = haxe.Rest.of(a);
		final implicit:haxe.Rest<Int> = a;
		a[0] = 7;
		return [
			list(),
			list(3),
			list(2, 5),
			list(...a),
			list(...rest),
			list(...implicit),
			forward(6, 3),
			boxes(a),
			boxes(...[a, a])
		].join("|");
	}

	static var initial:Int;

	static function __init__()
		initial = 42;

	public static function initialized()
		return initial;

	public static function startup(?prefix:String = "ok", ?suffix:String):String {
		if (suffix == null)
			suffix = "!";
		return prefix + suffix;
	}

	/** Compare both runtimes against the compiler's macro evaluator for cases
		where the native JS library makes different choices. */
	public static function evalCases() {
		final value = Type.createEnum(CorpusToken, "Word", ["short"]);
		final missing = try Type.enumConstructor(Type.createEnum(CorpusToken, "missing")) catch (s:String) s;
		final omitted = try Type.enumConstructor(Type.createEnum(CorpusToken, "Word")) catch (s:String) s;
		final extra = try Type.enumConstructor(Type.createEnum(CorpusToken, "End", [1])) catch (e:haxe.Exception) e.message;
		return [
			writerSnapshots(),
			streamTypes(),
			streamErrors(),
			Type.enumConstructor(Type.typeof(1.0)),
			Std.string(Type.enumParameters(value).length),
			missing,
			omitted,
			extra,
			new Printer().printExpr(macro "a\x00b"),
			new Printer().printExpr(macro "a\\x00b"),
			new Printer().printExprs([macro "a\x00b", null], "\x00"),
			Std.string(StringTools.isSpace("🚀 ", 1)),
			StringTools.lpad("🚀", "x", 3),
			StringTools.rpad("🚀", "x", 3),
			StringTools.replace("a🚀b", "", "-"),
			Std.string(Math.fround(-0.5)),
			Std.string(1.0 / Math.fround(-0.5) == Math.POSITIVE_INFINITY)
		].join("|");
	}

	/** A short payload is legal at creation. The VM supplies null for a missing slot. */
	public static function missingParameter() {
		return switch Type.createEnum(CorpusToken, "Word", ["short"]) {
			case Word("short", n): n;
			default: -1;
		}
	}

	static function defaults(a:Int = 10, ?b:String = "hi")
		return b + a;

	static function describe(token:CorpusToken) {
		return switch token {
			case Word(s, n) if (n > 1): s + n;
			case Word(s, _): s;
			case Empty | End: "-";
		}
	}

	public static function referenceOnly(api:{function missing():String;}):String {
		final f = api.missing;
		return Type.enumConstructor(Type.typeof(f));
	}

	public static function callbacks(input:Array<Int>):Int {
		return Lambda.foldi(input, (value, sum, i) -> sum + value * i, 0);
	}

	public static function language() {
		sequence = 0;
		final row = new CorpusRow(null);
		final byInterface:CorpusNamed = row;
		final caught = try throw row catch (e:CorpusNamed) e.label("caught");
		final words:CorpusWords = "one,two";
		final extra = words + "three";
		final text:String = extra;
		final pieces = switch text.split("/") {
			case [a, b, c] if (a != c): b + a + c;
			default: "miss";
		}
		final callbacks:Array<() -> Int> = [];
		for (i in 0...3) {
			var count = i;
			function next()
				return ++count;
			callbacks.push(() -> next() + count);
		}
		function local(n:Int = 4)
			return n + 1;
		return [
			CorpusRow.stamp(),
			startup(null, null),
			defaults(),
			defaults(null, "ok"),
			defaults(8, null),
			Std.string(local()),
			row.label(null),
			byInterface.label("a"),
			caught,
			extra[1],
			text,
			pieces,
			describe(Word("name", 2)),
			describe(Word("other", 0)),
			describe(Empty),
			[for (f in callbacks) f()].join(","),
			[for (f in callbacks) f()].join(",")
		].join("|");
	}

	public static function kinds() {
		final row = new CorpusRow();
		return [
			Std.isOfType(row, CorpusNamed),
			Std.isOfType(row, CorpusEntry),
			Std.isOfType(row, CorpusBase),
			Std.isOfType(row, CorpusRow),
			Std.isOfType(row, String),
			Std.isOfType(1, Int),
			Std.isOfType(1, Float),
			Std.isOfType(1.25, Int),
			Std.isOfType(false, Bool),
			Std.isOfType("s", String),
			Std.isOfType([], Array),
			Std.isOfType(new haxe.ds.StringMap<Int>(), haxe.Constraints.IMap),
			Std.isOfType(new haxe.ds.IntMap<Int>(), haxe.Constraints.IMap),
			Std.isOfType(new haxe.ds.ObjectMap<CorpusRow, Int>(), haxe.Constraints.IMap),
			Std.isOfType(new haxe.ds.EnumValueMap<CorpusToken, Int>(), haxe.Constraints.IMap),
			Std.isOfType(Word("", 0), CorpusToken),
			Std.isOfType(CorpusRow, Class),
			Std.isOfType(CorpusToken, Enum),
			Std.isOfType(CorpusRow, Enum)
		].join(",");
	}

	/** The macro evaluator keeps writers usable after a read. The JS library
		can share storage, so compare both interpreters with the eval result. */
	static function writerSnapshots() {
		final b = new BytesBuffer();
		final o = new BytesOutput();
		b.addByte(10);
		o.writeByte(10);
		o.bigEndian = true;
		b.getBytes().set(0, 99);
		o.getBytes().set(0, 99);
		final first = [b.length, o.length, b.getBytes().get(0), o.getBytes().get(0)].join(",");
		b.addByte(11);
		o.writeInt32(0x01020304);
		b.addString("é", UTF8);
		o.writeString("é", UTF8);
		final bytes = Bytes.ofString("é", UTF8);
		return [
			first,
			b.getBytes().toHex(),
			o.getBytes().toHex(),
			bytes.getString(0, 2, UTF8),
			new BytesInput(bytes).readString(2, UTF8)
		].join("/");
	}

	static function inspect<T>(value:T, expected:Class<T>) {
		final cls = Type.getClass(value);
		final name = Type.getClassName(cls);
		final kind = switch Type.typeof(value) {
			case TClass(c): Type.getClassName(c);
			default: "missing class";
		}
		return [
			name,
			kind,
			Std.string(cls == expected),
			Std.string(Std.isOfType(value, expected)),
			Std.string(Type.resolveClass(name) == expected),
			Type.getClassName(Type.getSuperClass(cls)),
			Std.string(value)
		].join("/");
	}

	static function streamTypes() {
		final list = new haxe.ds.List<Int>();
		list.add(1);
		list.add(2);
		final input = new BytesInput(Bytes.alloc(0));
		final out = new BytesOutput();
		final buffer = new BytesBuffer();
		return [
			list.join(null),
			inspect(list, haxe.ds.List),
			inspect(input, BytesInput),
			inspect(out, BytesOutput),
			inspect(buffer, BytesBuffer),
			inspect(new Eof(), Eof),
			Std.string(Std.isOfType(input, Input)),
			Std.string(Std.isOfType(out, Output)),
			Std.string(Std.isOfType(buffer, Output)),
			Std.string(Type.resolveClass("haxe.io.Input") == Input),
			Std.string(Type.resolveClass("haxe.io.Output") == Output),
			Std.string(Type.getSuperClass(Input) == null),
			Std.string(Type.getSuperClass(Output) == null)
		].join("|");
	}

	/** A rejected catch must leave the original enum or Eof for later handlers. */
	static function streamErrors() {
		final bytes = Bytes.alloc(0);
		final error = try {
			bytes.sub(0, 1);
			"missing";
		} catch (_:BytesBuffer) {
			"buffer";
		} catch (_:BytesInput) {
			"input";
		} catch (_:BytesOutput) {
			"output";
		} catch (_:Input) {
			"base input";
		} catch (_:Output) {
			"base output";
		} catch (_:Bytes) {
			"bytes";
		} catch (_:Eof) {
			"eof";
		} catch (_:EReg) {
			"regex";
		} catch (_:StringBuf) {
			"string buffer";
		} catch (_:Printer) {
			"printer";
		} catch (e:haxe.io.Error) {
			Std.string(e);
		}
		final eof = try Std.string(new BytesInput(bytes).readByte()) catch (_:BytesInput) "input" catch (e:Eof) Std.string(e);
		return error + "/" + eof;
	}

	/** Use ordinary Haxe calls so the compiler supplies the property accesses,
		closures, iterator and typed catch used by actual macro code. */
	public static function lists() {
		final l = new haxe.ds.List<Int>();
		final empty = l.isEmpty() + "/" + l.pop() + "/" + l.first() + "/" + l.last();
		l.add(2);
		l.push(1);
		l.add(3);
		l.add(2);
		final before = l.toString() + "/" + l.length + "/" + l.first() + "/" + l.last();
		final removed = l.remove(2) + "/" + l.remove(7);
		final out = l.map(x -> x * 2).filter(x -> x > 2);
		final it = out.iterator();
		var order = "";
		while (it.hasNext())
			order += it.next();
		final after = l.pop() + "/" + l.join(",") + "/" + Std.string(out);
		l.clear();
		return [empty, before, removed, order, after, l.toString(), Std.string(l.isEmpty())].join("|");
	}

	public static function buffers() {
		final b = new haxe.io.BytesBuffer();
		final part = haxe.io.Bytes.ofString("abc");
		b.addByte(255);
		b.add(part);
		b.addBytes(part, 1, 2);
		b.addString("é");
		b.addInt32(0x12345678);
		b.addFloat(-1.25);
		b.addDouble(3.5);
		final len = b.length;
		return len + "/" + b.getBytes().toHex();
	}

	public static function streams() {
		final o = new haxe.io.BytesOutput();
		o.writeByte(255);
		o.writeInt32(-7);
		o.bigEndian = true;
		o.writeInt32(0x12345678);
		o.writeString("é");
		final count = o.writeBytes(haxe.io.Bytes.ofString("pqrstu"), 1, 4);
		final len = o.length;
		final b = o.getBytes();
		final i = new haxe.io.BytesInput(b);
		final header = i.length + "/" + i.position + "/" + i.readByte() + "/" + i.readInt32();
		i.bigEndian = true;
		final word = i.readInt32();
		final text = i.readString(2);
		final dest = haxe.io.Bytes.alloc(4);
		final n = i.readBytes(dest, 1, 2);
		final tail = i.readAll().toHex();
		final end = try Std.string(i.readByte()) catch (e:haxe.io.Eof) Std.string(e);
		i.position = 1;
		return count + "/" + len + "/" + b.toHex() + "/" + header + "/" + word + "/" + text + "/" + n + "/" + dest.toHex() + "/" + tail + "/" + end + "/"
			+ i.position + "/" + i.readByte();
	}

	public static function digest() {
		final s = "é🎈";
		return haxe.crypto.Md5.encode(s) + "/" + haxe.crypto.Md5.make(haxe.io.Bytes.ofString(s)).toHex();
	}

	/** Reflection through a parent must also work when its bodies are filtered out. */
	public static function emptyFields() {
		final empty = Type.createEmptyInstance(CorpusRow);
		return empty.first == null && empty.id == null;
	}

	public static function hierarchy() {
		return [
			Type.getSuperClass(CorpusRow) == CorpusBase,
			Type.getSuperClass(CorpusBase) == CorpusRoot,
			Type.getSuperClass(CorpusRoot) == null,
			Std.isOfType(Type.createEmptyInstance(CorpusRow), CorpusNamed)
		].join(",");
	}

	/** The class parameter keeps JS from specializing every downcast to instanceof. */
	static function asRow(value:CorpusNamed, target:Class<CorpusRow>)
		return Std.downcast(value, target);

	public static function classChecks() {
		final row = new CorpusRow();
		final byInterface:CorpusNamed = row;
		final missing:CorpusNamed = null;
		var t:Null<CorpusToken> = null;
		#if js
		// Haxe retains TCast until emission. Exercise its JS helper before emission too.
		@:privateAccess {
			if (js.Boot.__cast(byInterface, CorpusRow) != row || js.Boot.__cast(missing, CorpusRow) != null)
				return "unexpected checked conversion";
		}
		#end
		return [
			Type.getClass(row) == CorpusRow,
			Type.getSuperClass(Type.getClass(row)) == CorpusBase,
			Type.getSuperClass(String) == null,
			Type.getSuperClass(haxe.macro.Error) == haxe.Exception,
			Std.downcast(byInterface, CorpusRow) == row,
			Std.downcast(missing, CorpusRow) == null,
			Std.downcast(new CorpusBase(), CorpusRow) == null,
			asRow(byInterface, CorpusRow) == row,
			asRow(missing, CorpusRow) == null,
			cast(byInterface, CorpusRow) == row,
			cast(missing, CorpusRow) == null,
			Type.getEnum(t) == null,
			Type.getEnum(End) == CorpusToken
		].join(",");
	}

	public static function failedConversion() {
		final other:CorpusNamed = new CorpusBase();
		try {
			final row = cast(other, CorpusRow);
			return row.label();
		} catch (message:String) {
			return message;
		}
	}

	public static function reflection() {
		sequence = 0;
		final c = Type.resolveClass("CorpusRow");
		final row = Type.createInstance(CorpusRow, [7]);
		final empty = Type.createEmptyInstance(CorpusRow);
		final e = Type.resolveEnum("CorpusToken");
		final value = Type.createEnum(CorpusToken, "Word", ["token", 3]);
		final indexed = Type.createEnumIndex(CorpusToken, 1, ["token", 3]);
		final names = Type.getInstanceFields(CorpusRow);
		final statics = Type.getClassFields(CorpusRow);
		function compare(a:String, b:String)
			return a < b ? -1 : a > b ? 1 : 0;
		names.sort(compare);
		statics.sort(compare);
		return [
			Type.getClassName(c),
			Type.getEnumName(e),
			Std.string(c == CorpusRow),
			Std.string(e == CorpusToken),
			row.label(),
			Std.string(empty.first == null && empty.id == null),
			Std.string(sequence),
			Type.enumConstructor(value),
			Type.enumParameters(value).join(":"),
			Std.string(Type.enumIndex(value)),
			Std.string(Type.enumEq(indexed, value)),
			Std.string(Type.enumEq(value, End)),
			Std.string(Type.createEnum(CorpusToken, "End") == End),
			Type.allEnums(CorpusToken).join(","),
			Type.getEnumConstructs(CorpusToken).join(","),
			statics.join(","),
			names.join(","),
			Std.string(Type.resolveClass("AbsentRow") == null && Type.resolveEnum("AbsentTag") == null)
		].join("|");
	}

	static function kind(v:Type.ValueType)
		return switch v {
			case TClass(c): Type.getClassName(c);
			case TEnum(e): Type.getEnumName(e);
			default: Type.enumConstructor(v);
		}

	public static function typeOf() {
		return [
			           kind(Type.typeof(null)),        kind(Type.typeof(1)),      kind(Type.typeof(1.25)),     kind(Type.typeof(false)),
			         kind(Type.typeof({a: 1})), kind(Type.typeof(defaults)),       kind(Type.typeof("s")),        kind(Type.typeof([])),
			kind(Type.typeof(new CorpusRow())),      kind(Type.typeof(End)), kind(Type.typeof(CorpusRow)), kind(Type.typeof(CorpusToken))
		].join(",");
	}

	public static function numbers() {
		final ints = [
			for (s in ["0x2b", "0X2F!", "  +37px", " -0xA", "-85.3", "bad", "0x?"])
				Std.string(Std.parseInt(s))
		];
		final x = Std.parseFloat("  -2.5e+1kg");
		final y = 1.75;
		return ints.join(",") + "|" + x + "|" + Std.int(-y) + "|" + Std.int(Math.NaN) + "|" + [
			Math.isNaN(Std.parseFloat("invalid")),
			Math.abs(x) == 25,
			Math.min(x, y) == x,
			Math.max(x, y) == y,
			Math.floor(y) == 1,
			Math.ceil(y) == 2,
			Math.round(y) == 2,
			Math.ffloor(y) == 1,
			Math.fceil(y) == 2,
			Math.fround(y) == 2,
			Math.pow(2, 3) == 8,
			Math.sqrt(81) == 9,
			Math.sin(0) == 0,
			Math.cos(0) == 1,
			Math.tan(0) == 0,
			Math.asin(1) == Math.PI / 2,
			Math.acos(-1) == Math.PI,
			Math.atan(1) == Math.PI / 4,
			Math.atan2(1, 0) == Math.PI / 2,
			Math.log(1) == 0,
			Math.exp(0) == 1,
			Math.isNaN(Math.NaN),
			!Math.isFinite(Math.POSITIVE_INFINITY),
			!Math.isFinite(Math.NEGATIVE_INFINITY),
			Math.isFinite(x)
		].join(",");
	}

	public static function strings() {
		final src = "  <a&'\">  ";
		final s = StringTools.trim(src);
		final escaped = StringTools.htmlEscape(s, true);
		final url = StringTools.urlEncode("a b/+");
		return [
			escaped,
			StringTools.htmlUnescape(escaped),
			url,
			StringTools.urlDecode(url),
			StringTools.ltrim(src),
			StringTools.rtrim(src),
			StringTools.replace(src, "a", "xy"),
			StringTools.hex(26, 4),
			StringTools.lpad("x", "ab", 4),
			StringTools.rpad("x", "ab", 4),
			StringTools.lpad("x", "", 4),
			StringTools.rpad("x", "", 4),
			Std.string(StringTools.fastCodeAt(s, 1)),
			Std.string(StringTools.isEof(StringTools.fastCodeAt(s, 99))),
			Std.string(StringTools.startsWith(s, "<") && StringTools.endsWith(s, ">") && StringTools.contains(s, "a&"))
		].join("|");
	}

	public static function collections() {
		final values = Lambda.flatten([[2, 3], [], [5]]);
		final copy = Lambda.concat(Lambda.array(values), [7]);
		final shifted = Lambda.mapi(copy, (i, x) -> i * 10 + x);
		final odds = Lambda.filter(copy, x -> x % 2 == 1);
		var total = 0;
		Lambda.iter(odds, x -> total += x);
		return [
			Lambda.map(values, x -> x * 2).join(","),
			shifted.join(","),
			odds.join(","),
			Std.string(total),
			Std.string(Lambda.fold(copy, (v, n) -> 10 * n + v, 0)),
			Std.string(Lambda.foldi(copy, (v, n, i) -> 10 * n + v * i, 0)),
			Std.string(Lambda.exists(copy, x -> x == 3)),
			Std.string(Lambda.foreach(copy, x -> x > 0)),
			Std.string(Lambda.has(copy, 2)),
			Std.string(Lambda.count(copy, x -> x < 6)),
			Std.string(Lambda.indexOf(copy, 5)),
			Std.string(Lambda.find(copy, x -> x > 3)),
			Std.string(Lambda.findIndex(copy, x -> x > 3)),
			Std.string(Lambda.findIndex(copy, x -> x > 10))
		].join("|");
	}

	public static function printer() {
		final p = new Printer("  ");
		final td = macro class RowSpec {
			@:tag("row") public var value:Array<String>;
		};
		td.pack = ["models"];
		final f = td.fields[0];
		final x = macro a + 2;
		return [
			p.printExpr(null),
			p.printTypeDefinition(null),
			p.printTypeDefinition(null, false),
			p.printExprs([null, x, null], " / "),
			p.printExpr(x),
			p.printComplexType(macro :Array<String>),
			p.printField(f),
			p.printTypeDefinition(td),
			p.printTypeDefinition(td, false),
			p.printTypePath({
				pack: ["haxe", "ds"],
				name: "StringMap"
			}),
			p.printMetadata(f.meta[0]),
			new Printer().printExprs([x, macro 7], " / ")
		].join("|");
	}
}
