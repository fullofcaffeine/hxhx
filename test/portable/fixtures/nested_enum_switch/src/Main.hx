enum Kw {
	KTrue;
	KFalse;
	KNull;
}

enum Tok {
	TKeyword(k:Kw);
	TOther(c:Int);
}

class Main {
	static function eval(t:Tok):String {
		return switch (t) {
			case TKeyword(k):
				switch (k) {
					case KTrue: "t";
					case KFalse: "f";
					case KNull: "n";
				}
			case TOther(_):
				"other";
		}
	}

	/** Every inner case returns, including the grouped constructors. */
	static function keyword(t:Tok):Null<Tok> {
		switch (t) {
			case TKeyword(k):
				switch (k) {
					case KTrue, KFalse: return t;
					case KNull: return null;
				}
			case TOther(_):
				return null;
		}
	}

	static function main() {
		final input = TKeyword(KFalse);
		if (keyword(input) != input || keyword(TKeyword(KNull)) != null || keyword(TOther(2)) != null)
			throw "nested enum switch lost a return";
		Sys.println("true=" + eval(TKeyword(KTrue)));
		Sys.println("false=" + eval(TKeyword(KFalse)));
		Sys.println("null=" + eval(TKeyword(KNull)));
		Sys.println("other=" + eval(TOther(1)));
		Sys.println("OK nested_enum_switch");
	}
}
