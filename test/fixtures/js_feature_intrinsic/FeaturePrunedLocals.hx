/** Feature-selected branches may declare locals, closures, catches, loops, and defaults. */
class FeaturePrunedLocals {
	static function defaultWithFeature(value:Int->Int = untyped __feature__("probe.def", function(defActive:Int):Int {
		return defActive + 90;
	}, function(defFallback:Int):Int {
		return defFallback + 7;
	})):Int {
		return value(0);
	}

	static function exercise(seed:Int):String {
		var kept = seed + 1;
		var liveClosure = function(delta:Int):Int {
			return kept + delta;
		};
		untyped __feature__("probe.off", {
			var old = kept;
			var e = old + 2;
			var nestedLambda = function(p:Int):Int {
				var inner = p + old;
				return inner;
			};
			function nestedHelper(q:Int):Int {
				var helperLocal = q + e;
				return helperLocal;
			}
			try {
				var inTry = nestedLambda(1) + nestedHelper(2);
				trace("wrong:off:" + inTry);
			} catch (err:Dynamic) {
				var inCatch = err;
				trace("wrong:catch:" + inCatch);
			}
			for (i in [0, 1]) {
				var loopLocal = i;
				trace("wrong:loop:" + loopLocal);
			}
			var comp = [for (item in [1, 2]) item + kept];
			switch (kept) {
				case matched:
					var inSwitch = matched + comp.length;
					trace("wrong:switch:" + inSwitch);
			}
			untyped __feature__("probe.nested_inside_off", {
				var deepOn = 1;
				trace("wrong:deepOn:" + deepOn);
			}, {
				var deepOff = 2;
				trace("wrong:deepOff:" + deepOff);
			});
		});
		var fromTwoArgActive:Int = untyped __feature__("probe.on", {
			var chosen = liveClosure(4);
			untyped __feature__("probe.nested_off", {
				var prunedNested = chosen + 100;
				trace("wrong:nested:" + prunedNested);
			});
			chosen;
		}, {
			var discardedFallback = 999;
			discardedFallback;
		});
		var fromTwoArgInactive:Int = untyped __feature__("probe.off", {
			var discardedPrimary = 888;
			discardedPrimary;
		}, {
			var keptFallback = kept + 10;
			keptFallback;
		});
		return fromTwoArgActive + ":" + fromTwoArgInactive + ":" + defaultWithFeature();
	}

	static function main():Void {
		trace(exercise(5));
	}
}
