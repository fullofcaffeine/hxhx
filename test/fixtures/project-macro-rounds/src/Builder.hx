#if macro
import haxe.macro.Context;
#end
import haxe.macro.Expr;

/**
	A project macro that defines a module whose code calls a macro of another class
	(haxe_ocaml-xc4n6), in the shape of upstream's `UnitBuilder`, whose spec modules call
	`unit.HelperMacros`. hxhx learns about `Helper.twice` only after `generate` ran, so it reruns the
	pass with one plugin for both.
**/
class Builder {
	public static macro function generate():Expr {
		#if macro
		// Incremented once per worker process: Round 2 runs in a clean union worker, so `Helper`
		// must observe `1` (proving Round 1 did not leak and Round 2 shares one macro VM).
		RoundState.generation = RoundState.generation + 1;
		final p = Context.currentPos();
		Context.defineModule("rounds.Generated", [
			{
				pack: ["rounds"],
				name: "Generated",
				pos: p,
				kind: TDClass(),
				fields: [
					{
						name: "value",
						kind: FFun({
							args: [],
							ret: macro :String,
							params: [],
							expr: macro return Helper.twice(21)
						}),
						pos: p,
						access: [APublic, AStatic]
					}
				]
			}
		]);
		return macro rounds.Generated.value();
		#else
		return null;
		#end
	}
}
