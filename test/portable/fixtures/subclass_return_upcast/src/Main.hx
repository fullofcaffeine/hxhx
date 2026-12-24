class Main {
	static final CACHED_EMPTY:EmptyBase = Factory.makeEmpty();

	static function main():Void {
		Sys.println("direct=" + Factory.describe(Factory.makeDirect(1, 10, 20, "dir")));
		Sys.println("explicitT=" + Factory.describe(Factory.makeExplicit(true)));
		Sys.println("explicitF=" + Factory.describe(Factory.makeExplicit(false)));
		Sys.println("ternaryT=" + Factory.describe(Factory.makeTernary(true)));
		Sys.println("ternaryF=" + Factory.describe(Factory.makeTernary(false)));
		Sys.println("local=" + Factory.describe(Factory.makeLocal()));
		final optSome = Factory.makeNullable(true);
		final optNone = Factory.makeNullable(false);
		Sys.println("optSome=" + (optSome != null ? Factory.describe(optSome) : "null"));
		Sys.println("optNone=" + (optNone != null ? Factory.describe(optNone) : "null"));
		Sys.println("empty=" + Factory.describeEmpty(CACHED_EMPTY));
		Sys.println("arg=" + Factory.passToArg());
		final mixed:Array<BasePos> = [Factory.makeDirect(10, 1, 2, "arr"), new BasePos(11, 3, 4)];
		Sys.println("mixed=" + mixed.map(p -> Factory.describe(p)).join(";"));
		Sys.println("ifaceT=" + Factory.makeNamed(true).label());
		Sys.println("ifaceF=" + Factory.makeNamed(false).label());
		Sys.println("closureT=" + Factory.describe(Factory.makeViaClosure(true)));
		Sys.println("closureF=" + Factory.describe(Factory.makeViaClosure(false)));
	}
}
