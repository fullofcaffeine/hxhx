private class CustomErr {
	public final msg:String;

	public function new(msg:String) {
		this.msg = msg;
	}
}

private class SubExn extends haxe.Exception {
	public final code:Int;

	public function new(msg:String, code:Int) {
		super(msg);
		this.code = code;
	}
}

private class DeepSubExn extends SubExn {
	public function new(msg:String, code:Int) {
		super(msg, code);
	}
}

private enum FailureKind {
	Code(n:Int);
	Label(s:String);
}

class Main {
	static function throwCustom(msg:String):Void {
		throw new CustomErr(msg);
	}

	static function rethrowThroughException(action:Void->Void):Void {
		try {
			action();
		} catch (error:haxe.Exception) {
			throw error;
		}
	}

	static function main() {
		// 1. Plain class rethrown via catch (e:haxe.Exception) matches outer catch (c:CustomErr).
		try {
			rethrowThroughException(() -> throwCustom("typer-diag"));
			Sys.println("1:miss");
		} catch (c:CustomErr) {
			Sys.println("1:custom=" + c.msg);
		} catch (e:haxe.Exception) {
			Sys.println("1:exn=" + e.message);
		}

		// 2. Rethrowing via catch (e:haxe.Exception) preserves wrapper identity for outer catch (e2:haxe.Exception).
		var saved:haxe.Exception = null;
		try {
			try {
				throwCustom("id-check");
			} catch (e:haxe.Exception) {
				saved = e;
				throw e;
			}
		} catch (e2:haxe.Exception) {
			Sys.println("2:same=" + (e2 == saved));
		}

		// 3. Explicit ValueException caught as ValueException and Exception preserves identity,
		//    and caught as plain class unwraps the payload.
		final explicit = new haxe.ValueException(new CustomErr("explicit-msg"));
		try {
			throw explicit;
		} catch (v:haxe.ValueException) {
			Sys.println("3a:ve-same=" + (v == explicit));
		}
		try {
			throw explicit;
		} catch (e:haxe.Exception) {
			Sys.println("3b:exn-same=" + (e == explicit));
		}
		try {
			throw explicit;
		} catch (c:CustomErr) {
			Sys.println("3c:unwrapped=" + c.msg);
		} catch (_:haxe.ValueException) {
			Sys.println("3c:wrong-ve");
		}

		// 4. Rethrowing primitives (String, Int, Bool, Float) and enum through catch (e:haxe.Exception).
		try {
			rethrowThroughException(() -> {
				throw "hello";
			});
		} catch (s:String) {
			Sys.println("4a:string=" + s);
		} catch (_:haxe.Exception) {
			Sys.println("4a:wrong-exn");
		}

		try {
			rethrowThroughException(() -> {
				throw 42;
			});
		} catch (_:Bool) {
			Sys.println("4b:wrong-bool");
		} catch (i:Int) {
			Sys.println("4b:int=" + i);
		} catch (_:haxe.Exception) {
			Sys.println("4b:wrong-exn");
		}

		try {
			rethrowThroughException(() -> {
				throw true;
			});
		} catch (_:Int) {
			Sys.println("4c:wrong-int");
		} catch (b:Bool) {
			Sys.println("4c:bool=" + b);
		} catch (_:haxe.Exception) {
			Sys.println("4c:wrong-exn");
		}

		try {
			rethrowThroughException(() -> {
				final f:Dynamic = 1.5;
				throw f;
			});
		} catch (_:Int) {
			Sys.println("4d:wrong-int");
		} catch (f:Float) {
			Sys.println("4d:float=" + f);
		} catch (_:haxe.Exception) {
			Sys.println("4d:wrong-exn");
		}

		// Enum rethrown through haxe.Exception, caught as enum, then rethrown again as enum.
		try {
			try {
				rethrowThroughException(() -> {
					throw FailureKind.Code(7);
				});
			} catch (k:FailureKind) {
				throw k;
			}
		} catch (k2:FailureKind) {
			final out = switch (k2) {
				case Code(n): "Code(" + n + ")";
				case Label(s): "Label(" + s + ")";
			};
			Sys.println("4e:enum=" + out);
		} catch (_:haxe.Exception) {
			Sys.println("4e:wrong-exn");
		}

		// 5. Subclasses of haxe.Exception match directly and NEVER unwrap ValueException.
		try {
			throw new DeepSubExn("deep", 99);
		} catch (e:SubExn) {
			Sys.println("5a:sub=" + e.message + ":" + e.code);
		} catch (_:haxe.Exception) {
			Sys.println("5a:wrong-exn");
		}

		final wrappedSub = new haxe.ValueException(new SubExn("inner", 5));
		try {
			throw wrappedSub;
		} catch (e:SubExn) {
			Sys.println("5b:wrong-sub=" + e.message);
		} catch (s:String) {
			Sys.println("5b:wrong-string=" + s);
		} catch (v:haxe.ValueException) {
			Sys.println("5b:ve-same=" + (v == wrappedSub));
		}

		final wrappedText = new haxe.ValueException("mixed-text");
		try {
			throw wrappedText;
		} catch (e:SubExn) {
			Sys.println("5c:wrong-sub=" + e.message);
		} catch (s:String) {
			Sys.println("5c:string=" + s);
		} catch (_:haxe.ValueException) {
			Sys.println("5c:wrong-ve");
		}

		// 6. Plain haxe.Exception with custom native payload does NOT unwrap into CustomErr.
		try {
			throw new haxe.Exception("plain-exn", null, new CustomErr("native-only"));
		} catch (c:CustomErr) {
			Sys.println("6:wrong-custom=" + c.msg);
		} catch (e:haxe.Exception) {
			Sys.println("6:exn=" + e.message);
		}

		// 7. ValueException(null) does not match String or CustomErr, matches ValueException.
		final nullVe = new haxe.ValueException(null);
		try {
			throw nullVe;
		} catch (_:String) {
			Sys.println("7:wrong-string");
		} catch (_:CustomErr) {
			Sys.println("7:wrong-custom");
		} catch (v:haxe.ValueException) {
			Sys.println("7:ve-null=" + (v == nullVe) + ":" + (v.value == null));
		}

		// 8. Unmatched catch chain preserves original ValueException identity on rethrow.
		try {
			try {
				throw explicit;
			} catch (_:String) {
				Sys.println("8:wrong-string");
			} catch (_:Int) {
				Sys.println("8:wrong-int");
			}
		} catch (v:haxe.ValueException) {
			Sys.println("8:rethrow-same=" + (v == explicit));
		}

		// 9. Clause order decides between ValueException and String when both are present.
		final orderVe = new haxe.ValueException("ordered");
		try {
			throw orderVe;
		} catch (v:haxe.ValueException) {
			Sys.println("9a:ve-first=" + (v == orderVe));
		} catch (s:String) {
			Sys.println("9a:wrong-string=" + s);
		}

		try {
			throw orderVe;
		} catch (s:String) {
			Sys.println("9b:string-first=" + s);
		} catch (_:haxe.ValueException) {
			Sys.println("9b:wrong-ve");
		}
	}
}
