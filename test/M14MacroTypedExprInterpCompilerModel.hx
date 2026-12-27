import haxe.Int64;
import haxe.crypto.*;
import haxe.io.*;
import haxe.macro.Context;
import haxe.macro.Expr;
import haxe.macro.Type;
import haxe.macro.TypedExprTools;

private typedef CompilerApi = {
	function define(name:String, ?value:String):Void;
	function allowPackage(path:String):Void;
	function nullSafety(path:String, ?mode:haxe.macro.Compiler.NullSafetyMode, ?recursive:Bool):Void;
	function getConfiguration():Null<haxe.macro.Compiler.CompilerConfiguration>;
}

/** Real eval declarations are loaded once per request. The native macro and
	the two standalone hosts execute the same generator and library cases. */
class M14MacroTypedExprInterpCompilerModel {
	#if (eval || macro)
	public static var output:String;
	static var typed = false;
	static var finished = false;

	public static function init(compiler:CompilerApi, tools:{function toString(t:Type):String;}) {
		compiler.define("m14_generator", "enabled");
		compiler.allowPackage("m14standalone");
		compiler.nullSafety("m14standalone", Loose, false);
		final conf = compiler.getConfiguration();
		if (conf.version != 4307 || conf.args.length == 0 || conf.stdPath.length == 0 || conf.mainClass == null || conf.platform != Eval
			|| !conf.packageRules.exists("js"))
			throw "configuration";
		final pc = conf.platformConfig;
		if (pc == null
			|| pc.staticTypeSystem
			|| !pc.sys
			|| pc.capturePolicy != WrapRef
			|| !pc.padNulls
			|| pc.addFinalReturn
			|| pc.overloadFunctions
			|| !pc.canSkipNonNullableArgument
			|| pc.reservedTypePaths.length != 0
			|| !pc.supportsFunctionEquality
			|| pc.usesUtf16
			|| !pc.thisBeforeSuper
			|| !pc.supportsThreads
			|| !pc.supportsUnicode
			|| pc.supportsRestArgs
			|| pc.supportsAtomics
			|| !pc.exceptions.avoidWrapping
			|| pc.exceptions.nativeThrows.length != 0
			|| pc.exceptions.nativeCatches.length != 0
			|| pc.exceptions.baseThrow.name != "Dynamic"
			|| pc.exceptions.wildcardCatch.pack.join(".") != "StdTypes"
			|| pc.scoping.scope != BlockScope
			|| pc.scoping.flags.length != 0)
			throw "eval platform configuration";
		pc.reservedTypePaths.push(pc.exceptions.baseThrow);
		pc.exceptions.nativeThrows.push(pc.exceptions.baseThrow);
		pc.exceptions.nativeCatches.push(pc.exceptions.wildcardCatch);
		pc.scoping.flags.push(NoShadowing);
		final again = compiler.getConfiguration().platformConfig;
		if (again.reservedTypePaths.length
			+ again.exceptions.nativeThrows.length
			+ again.exceptions.nativeCatches.length
			+ again.scoping.flags.length != 0)
			throw "platform configuration leaked";
		conf.args.resize(0);
		conf.packageRules.remove("js");
		conf.stdPath.resize(0);
		if (compiler.getConfiguration().args.length == 0
			|| compiler.getConfiguration().stdPath.length == 0
			|| !compiler.getConfiguration().packageRules.exists("js"))
			throw "configuration leaked";
		Context.addResource("m14_data", Bytes.ofString("seed"));
		try
			Context.registerModuleReuseCall("M14MacroTypedExprInterpCompilerRow", "init()")
		catch (e:String) {
			if (e.indexOf("no longer supported") < 0)
				throw e;
		}
		Context.onAfterTyping(batch -> {
			if (batch.length > 0)
				typed = true;
		});
		Context.onGenerate(types -> output = generate(types, tools));
		Context.onAfterGenerate(() -> {
			if (!typed || output == null)
				throw "missing generator event";
			finished = true;
		});
	}

	public static function result():String
		return finished ? output : "missing after-generation";

	public static function build():Array<Field> {
		final fields = Context.getBuildFields();
		final local = switch Context.getLocalType() {
			case TInst(c, _): c.get().name;
			default: throw "class required";
		};
		final name = "offset";
		final type = macro :Int;
		final extra = macro class Generated {
			public static var offset:$type = $v{local.length};

			public static function adjust(n:Int):Int
				return n + $i{name};
		};
		for (f in extra.fields)
			fields.push(f);
		return fields;
	}

	public static function expand(input:Expr, handles:{function getTypedExpr(e:Expr):TypedExpr;}):Expr {
		final args = Context.getCallArguments();
		if (args != null) {
			args.pop();
			if (Context.getCallArguments().length != args.length + 1)
				throw "aliased arguments";
		}
		final p = Context.currentPos();
		Context.warning("compiler-corpus-warning", p);
		Context.info("compiler-corpus-info", p);
		var count = 0;
		for (msg in Context.getMessages())
			switch msg {
				case Warning("compiler-corpus-warning", _) | Info("compiler-corpus-info", _):
					count++;
				default:
			}
		if (count != 2)
			throw "missing messages: " + count;
		Context.filterMessages(msg -> switch msg {
			case Warning("compiler-corpus-warning", _) | Info("compiler-corpus-info", _): false;
			default: true;
		});
		final value = Context.withImports(["haxe.io.Bytes"], ["StringTools"], () -> Context.typeExpr(input));
		if (Context.getTypedExpr(value) == null)
			throw "missing typed syntax";
		final invalid = try {
			handles.getTypedExpr(macro 7);
			"accepted";
		} catch (e:String)
			e;
		if (invalid != "Invalid stored expression")
			throw "invalid handle " + invalid;
		final restored = handles.getTypedExpr(Context.storeTypedExpr(value));
		final stored = Context.storeTypedExpr(restored);
		final data = haxe.Resource.getBytes("m14_data");
		data.set(0, 0);
		if (haxe.Resource.getString("m14_data") != "seed" || !haxe.Resource.listNames().contains("m14_data"))
			throw "resource mutation";
		final tag = Xml.parse("<run/>").firstElement().nodeName;
		final stamp = DateTools.format(Date.fromString("2026-12-27"), "%F");
		final checksum:Int64 = Int64.make(1, 1);
		final prefix = tag + ":" + stamp + ":" + Int64.toStr(checksum + 2) + ":";
		return macro $v{prefix} + $stored;
	}

	/** Emit a small prefix instruction stream. Visit children in execution
		tree order, retaining the class, member names and integer operands. */
	static function walk(e:TypedExpr, code:Array<String>) {
		switch e.expr {
			case TConst(TString(s)):
				code.push("string " + s);
			case TConst(TInt(i)):
				code.push("int " + i);
			case TLocal(v):
				code.push("arg");
			case TBinop(OpAdd, _, _):
				code.push("add");
			case TBinop(OpMult, _, _):
				code.push("mul");
			case TField(_, FStatic(_, field)):
				code.push("load " + field.get().name);
			case TReturn(_):
				code.push("ret");
			default:
		}
		TypedExprTools.iter(e, child -> walk(child, code));
	}

	public static function generate(types:Array<Type>, tools:{function toString(t:Type):String;}):String {
		final lines = [];
		final manifest = Xml.createElement("module");
		for (t in types)
			switch t {
				case TInst(c, _) if (c.get().name == "M14MacroTypedExprInterpCompilerRow"):
					final name = tools.toString(t);
					manifest.set("name", name);
					for (field in c.get().statics.get()) {
						final body = field.expr();
						if (body == null)
							continue;
						final code = [];
						walk(body, code);
						lines.push(name + "." + field.name + " = " + code.join(" "));
						final entry = Xml.createElement("field");
						entry.set("name", field.name);
						entry.addChild(Xml.createPCData(code.join(" ")));
						manifest.addChild(entry);
					}
				default:
			}
		if (lines.length != 4)
			throw "expected four compiler fields, got " + lines.length;
		final source = lines.join("\n")
			+ "\n"
			+ haxe.Json.stringify({fields: lines, name: manifest.get("name"), count: lines.length})
			+ "\n"
			+ manifest.toString();
		final b = Bytes.ofString(source);
		final sum = Int64.make(Crc32.make(b), Adler32.make(b));
		return [
			source,
			Sha256.make(b).toHex(),
			Std.string(Crc32.make(b)),
			Sha1.make(b).toHex(),
			Int64.toStr(sum)
		].join("\n");
	}

	public static function dates():String {
		final d = new Date(2026, 11, 27, 8, 30, 45);
		final dt = DateTools.delta(d, 1250);
		final parts = DateTools.parse(98765432.5);
		final copy:Date = haxe.Unserializer.run(haxe.Serializer.run(dt));
		return [
			DateTools.format(d, "%Y %m %d %H %M %S %F %T %R %a %A %b %B %u %w %I %p %k %l %% %D %e %C %r %s"),
			Std.string(Date.fromString("01:02:03").getTime()),
			Std.string(DateTools.getMonthDays(d)),
			Std.string(DateTools.seconds(1.5) + DateTools.minutes(3) + DateTools.hours(2) + DateTools.days(1)),
			Date.fromTime(-1).toString(),
			Std.string(Date.fromTime(2000.5).getTime()),
			Std.string(d.getDate()),
			Std.string(d.getMonth()),
			Std.string(d.getFullYear()),
			Std.string(d.getHours()),
			Std.string(d.getMinutes()),
			Std.string(d.getSeconds()),
			Std.string(DateTools.make(parts)),
			Std.string(copy.getTime()),
			copy.toString(),
			haxe.Serializer.run(d),
			Std.string(d.getDay()),
			Std.string(d.getTimezoneOffset()),
			Std.string(d.getUTCFullYear()),
			Std.string(d.getUTCMonth()),
			Std.string(d.getUTCDate()),
			Std.string(d.getUTCDay()),
			Std.string(d.getUTCHours()),
			Std.string(d.getUTCMinutes()),
			Std.string(d.getUTCSeconds())
		].join("|");
	}

	/** Exercise the compiler's actual operator lowering, including aliasing
		across postfix updates and reference comparisons inside containers. */
	public static function wordUpdates():String {
		var x = Int64.make(1, -1);
		final z = x;
		final a = x++;
		final b = ++x;
		final c = x--;
		final d = --x;
		final copy = z.copy();
		final map = new haxe.ds.ObjectMap<Int64, Bool>();
		map.set(z, true);
		final overflow = try Int64.toStr(@:privateAccess Int64.intDiv(-2147483648, Int64.ofInt(-1))) catch (e:String) e;
		return [
			Int64.toStr(z),
			Int64.toStr(a),
			Int64.toStr(b),
			Int64.toStr(c),
			Int64.toStr(d),
			Int64.toStr(x),
			Std.string(z == copy),
			Std.string(map.exists(copy)),
			Std.string(map.exists(a)),
			Std.string([z].contains(copy)),
			Std.string([z].indexOf(copy)),
			Std.string(Type.enumEq(haxe.ds.Option.Some(z), haxe.ds.Option.Some(copy))),
			Context.signature([z, copy, z]),
			overflow
		].join("|");
	}

	public static function boundaries():String {
		final results = [];
		for (t in [100, -10]) {
			final values:Array<haxe.extern.EitherType<Date, Int>> = [Date.fromTime(t), -1, -1];
			final wire = haxe.Serializer.run(values);
			results.push(wire);
			results.push(haxe.Serializer.run(haxe.Unserializer.run(wire)));
		}
		results.push(new Date(1899, 12, 1, 0, 0, 0).toString());
		final text = Xml.createPCData("text");
		results.push(try text.nodeName catch (e:String) e);
		results.push(try Xml.createElement("a").nodeValue catch (e:String) e);
		results.push(try text.firstElement().nodeName catch (e:String) e);
		for (s in ["<a><!--   --></a>", "<a><![CDATA[]]></a>", "<a><?p?></a>", "<a>  </a>"])
			results.push(Xml.parse(s).toString());
		final nested = Xml.createElement("outer");
		nested.addChild(Xml.createProcessingInstruction("go"));
		nested.addChild(Xml.createDocType("inner"));
		nested.addChild(Xml.createElement("inner"));
		results.push(haxe.xml.Printer.print(nested, true));
		return results.join("|");
	}

	public static function words():String {
		final x:Int64 = 1;
		final y = x + 2;
		final z = Int64.parseString("-81985529216486895");
		final q = Int64.divMod(z, y);
		final wire = new haxe.Serializer();
		wire.useCache = true;
		wire.serialize([z, z.copy(), z]);
		return [
			Std.string(y),
			Std.string(x == y),
			Std.string(z.high),
			Std.string(z.low),
			Int64.toStr(Int64.add(y, z)),
			Int64.toStr(z * y),
			Std.string(q.quotient),
			Std.string(q.modulus),
			Std.string(z >>> 35),
			Std.string(z >> 6),
			Std.string(z << 3),
			haxe.Serializer.run(z),
			wire.toString(),
			Std.string(Int64.isInt64(z)),
			Std.string(Int64.compare(x, z)),
			Std.string(Int64.ucompare(x, z)),
			Std.string(-z),
			Std.string(z & y),
			Std.string(z | y),
			Std.string(z ^ y),
			Std.string(~z),
			Std.string(Int64.fromFloat(-4.9))
		].join("|");
	}

	public static function xml():String {
		final doc = haxe.xml.Parser.parse('<?xml version="1.0"?><r a="&amp;" z="x"><b>text</b></r>', true);
		final root = doc.firstElement();
		final b = root.firstChild();
		b.nodeName = "child";
		b.firstChild().nodeValue = "<&>";
		root.insertChild(Xml.createComment("note"), 0);
		root.addChild(Xml.createCData("raw"));
		root.set("k", "a'b");
		root.set("temp", "1");
		root.remove("temp");
		final removed = Xml.createElement("temp");
		root.addChild(removed);
		if (!root.removeChild(removed) || removed.parent != null || root.exists("temp"))
			throw "XML mutation";
		final second = Xml.createDocument();
		second.addChild(Xml.createProcessingInstruction("work"));
		second.addChild(Xml.createDocType("result"));
		second.addChild(Xml.createElement("result"));
		final nodes = [for (c in second) c.nodeType.toString()];
		final elems = [for (c in second.elements()) c.nodeName];
		final keys = [for (k in root.attributes()) k];
		final children = [for (c in root.elementsNamed("child")) c.nodeName];
		if (b.parent != root || !root.exists("k") || root.get("a") != "&" || b.nodeType != Xml.Element)
			throw "xml identity";
		return [
			keys.join(","),
			second.toString(),
			nodes.join(","),
			elems.join(","),
			children.join(","),
			doc.toString(),
			haxe.xml.Printer.print(doc, true)
		].join("|");
	}

	public static function failures():String {
		final xml = try {
			haxe.xml.Parser.parse("<a>é😀</b>", true);
			"missed";
		} catch (e:haxe.xml.Parser.XmlParserException)
			Std.string(e) + "/" + e.position;
		final date = try Date.fromString("bad").toString() catch (e:String) e;
		final format = try DateTools.format(Date.fromTime(0), "%j") catch (e:haxe.Exception) e.message;
		final overflow = try Int64.toStr(Int64.parseString("9223372036854775808")) catch (e:String) e;
		final zero = try Int64.toStr(Int64.divMod(1, 0).quotient) catch (e:String) e;
		final input = new StringInput("abc\r\ndef");
		final base = try throw input catch (i:BytesInput) i;
		final line = base.readLine();
		final end = try base.readUntil(10) catch (_:Eof) "eof";
		return [
			xml,
			date,
			format,
			overflow,
			zero,
			line,
			end,
			Std.string(Std.isOfType(input, Input)),
			Std.string(input == cast(base, StringInput))
		].join("|");
	}

	public static function ordering():String {
		final strings = ["a" => 1, "e" => 2, "b" => 5, "😀" => 3, "\uE000" => 4];
		final integers = [1 => 0, 0 => 1, -1 => 2, 1000 => 3];
		for (i in 0...20)
			integers.set(19 - i, i);
		integers.remove(19);
		integers.set(19, 99);
		final obj = {a: 1, e: 2, b: 5};
		return [
			[for (k in strings.keys()) k].join(","),
			strings.toString(),
			[for (k in integers.keys()) k].join(","),
			integers.toString(),
			Std.string(obj),
			haxe.Json.stringify(obj),
			haxe.Json.stringify(strings),
			haxe.Serializer.run(integers),
			haxe.macro.ExprTools.toString(Context.makeExpr(obj, Context.currentPos())),
			haxe.macro.ExprTools.toString(Context.makeExpr(strings, Context.currentPos())),
			haxe.macro.ExprTools.toString(Context.makeExpr(integers, Context.currentPos()))
		].join("|");
	}

	public static function binary():String {
		final input = new StringInput("abc");
		final bytes = input.readAll();
		final crc = new Crc32();
		crc.byte(97);
		crc.update(bytes, 1, 2);
		final ad = new Adler32();
		ad.update(bytes, 0, 3);
		final check = Adler32.read(new BytesInput(Bytes.ofHex("024d0127")));
		final fp = FPHelper.doubleToI64(-12.25);
		return [
			Type.getClassName(Type.getSuperClass(StringInput)),
			Std.string(Std.isOfType(input, BytesInput)),
			Std.string(crc.get()),
			Std.string(ad.equals(check)),
			Std.string(check.get()),
			Sha1.encode("abc"),
			Std.string(FPHelper.floatToI32(1.25)),
			Std.string(FPHelper.i32ToFloat(0x3f800000)),
			Std.string(fp),
			Std.string(FPHelper.i64ToDouble(fp.low, fp.high))
		].join("|");
	}
	#end
}
