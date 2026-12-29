package hxhxmacrointerp;

import hxhxmacrointerp.MacroInterpAlloc;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpOps;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;
import hxhxmacrointerp.MacroTypedExprInterp as VM;
import hxhxmacrointerp.MacroInterpControl.ThrowSignal;

/** Stay within the shared calendar range (100 million days from the epoch).
	Eval can store larger seconds but a subsequent calendar read can abort. */
private function validate(t:Float):Float {
	if (!Math.isFinite(t) || Math.isNaN(t) || Math.abs(t) > 8640000000000000.)
		throw ThrowSignal(VString("Invalid date"));
	return t;
}

function formatLocal(t:Float):String
	return switch local(t, Field("toString")) {
		case VString(s): s;
		default: throw new Unsupported("Invalid date string");
	}

function fromTime(t:Float):Value
	return dateValue(validate(t) / 1000 * 1000);

/** Check the normalized local calendar before invoking the host. A month,
	day or time carry can move the date across the 1900 mktime boundary. */
private function calendar(y:Int, m:Int, d:Int, h:Int, i:Int, s:Int):Value {
	final wall = utc(y, m, d, h, i, s);
	if (wall < -2208988800000.)
		throw ThrowSignal(VString("Invalid date"));
	validate(wall);
	final timestamp = try {
		final parts = Date.fromTime(wall);
		new Date(parts.getUTCFullYear(), parts.getUTCMonth(), parts.getUTCDate(), parts.getUTCHours(), parts.getUTCMinutes(), parts.getUTCSeconds()).getTime();
	} catch (signal:MacroInterpControl) {
		throw signal;
	} catch (_:haxe.Exception) {
		throw ThrowSignal(VString("Invalid date"));
	}
	return dateValue(validate(timestamp));
}

function parse(s:String):Value {
	if (s.length == 8 && ~/^[0-9]{2}:[0-9]{2}:[0-9]{2}$/.match(s))
		return dateValue(((Std.parseInt(s.substr(0, 2)) * 60 + Std.parseInt(s.substr(3, 2))) * 60 + Std.parseInt(s.substr(6, 2))) * 1000.);
	if ((s.length != 10 && s.length != 19) || !~/^[0-9]{4}-[0-9]{2}-[0-9]{2}( [0-9]{2}:[0-9]{2}:[0-9]{2})?$/.match(s))
		throw ThrowSignal(VString("Invalid date format : " + s));
	function component(offset:Int):Int
		return offset >= s.length ? 0 : Std.parseInt(s.substr(offset, 2));
	return calendar(Std.parseInt(s.substr(0, 4)), component(5) - 1, component(8), component(11), component(14), component(17));
}

/** Compute UTC without a local daylight-saving adjustment. Count complete
	Gregorian years and normalize a month outside the ordinary 0...11 range. */
private function utc(y:Int, m0:Int, day:Int, h:Int, m:Int, s:Int):Float {
	final overflow = Math.ffloor(m0 / 12);
	final year = y + overflow;
	final month = Std.int(m0 - overflow * 12);
	function leaps(y:Float)
		return Math.ffloor(y / 4) - Math.ffloor(y / 100) + Math.ffloor(y / 400);
	final days = 365. * (year - 1970)
		+ leaps(year - 1)
		- leaps(1969)
		+ [0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334][month] + day - 1;
	final extra = month >= 2 && year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) ? 1 : 0;
	return (((days + extra) * 24 + h) * 60 + m) * 60000 + s * 1000.;
}

function invoke(vm:VM, name:String, a:Array<Value>):Value {
	return switch a {
		case [VInt(y), VInt(m), VInt(d), VInt(h), VInt(i), VInt(s)] if (name == "new"):
			calendar(y, m, d, h, i, s);
		case [VInt(y), VInt(m), VInt(d), VInt(h), VInt(i), VInt(s)] if (name == "makeUtc"): VFloat(utc(y >= 0 && y < 100 ? y + 1900 : y, m, d, h, i, s));
		case [n] if (name == "fromTime"): fromTime(number(n));
		case [VString(s)] if (name == "fromString"):
			vm.spend(s.length);
			parse(s);
		case [] if (name == "now"): dateValue(Date.now().getTime());
		case [VDate(t, _), VString(f)] if (name == "format"):
			vm.spend(f.length);
			try {
				local(t, Format(f));
			} catch (e:haxe.exceptions.NotImplementedException) {
				throw ThrowSignal(vm.program.construct(vm, "haxe.exceptions.NotImplementedException", [VString(e.message)]));
			}
		case [VDate(t, _), delta] if (name == "delta"): fromTime(t + number(delta));
		case [n] if (name == "seconds"): VFloat(DateTools.seconds(number(n)));
		case [n] if (name == "minutes"): VFloat(DateTools.minutes(number(n)));
		case [n] if (name == "hours"): VFloat(DateTools.hours(number(n)));
		case [n] if (name == "days"): VFloat(DateTools.days(number(n)));
		case [VDate(t, _)] if (name == "getMonthDays"): local(t, MonthDays);
		case [n] if (name == "parse"):
			final p = DateTools.parse(number(n));
			objectValue([
				"ms" => VFloat(p.ms),
				"seconds" => VInt(p.seconds),
				"minutes" => VInt(p.minutes),
				"hours" => VInt(p.hours),
				"days" => VInt(p.days)
			]);
		case [VObject(p, _)] if (name == "make"):
			VFloat(DateTools.make({
				ms: number(p.get("ms")),
				seconds: integer(p.get("seconds")),
				minutes: integer(p.get("minutes")),
				hours: integer(p.get("hours")),
				days: integer(p.get("days"))
			}));
		default: throw new Unsupported('Invalid date operation $name');
	}
}

function method(t:Float, name:String, args:Array<Value>):Value {
	if (args.length != 0)
		throw new Unsupported("Date methods take no parameters");
	if (name == "getTime")
		return VFloat(validate(t));
	return local(t, Field(name));
}

private enum CalendarRead {
	Format(pattern:String);
	MonthDays;
	Field(name:String);
}

/** Eval stores seconds as a float and truncates toward zero for calendar
	fields. Keep fractional milliseconds out of the host's calendar conversion. */
private function local(t:Float, operation:CalendarRead):Value {
	validate(t);
	final d = try Date.fromTime((t < 0 ? Math.fceil(t / 1000) : Math.ffloor(t / 1000)) * 1000) catch (signal:MacroInterpControl) {
		throw signal;
	} catch (_:haxe.Exception)
		throw ThrowSignal(VString("Invalid date"));

	return switch operation {
		case Format(pattern): VString(DateTools.format(d, pattern));
		case MonthDays: VInt(DateTools.getMonthDays(d));
		case Field(name): switch name {
				case "toString": VString(d.toString());
				case "getFullYear": VInt(d.getFullYear());
				case "getMonth": VInt(d.getMonth());
				case "getDate": VInt(d.getDate());
				case "getDay": VInt(d.getDay());
				case "getHours": VInt(d.getHours());
				case "getMinutes": VInt(d.getMinutes());
				case "getSeconds": VInt(d.getSeconds());
				case "getUTCFullYear": VInt(d.getUTCFullYear());
				case "getUTCMonth": VInt(d.getUTCMonth());
				case "getUTCDate": VInt(d.getUTCDate());
				case "getUTCDay": VInt(d.getUTCDay());
				case "getUTCHours": VInt(d.getUTCHours());
				case "getUTCMinutes": VInt(d.getUTCMinutes());
				case "getUTCSeconds": VInt(d.getUTCSeconds());
				case "getTimezoneOffset":
					// Use the same whole second as the calendar fields. Native mktime can reject years before 1900.
					final wall = utc(d.getFullYear(), d.getMonth(), d.getDate(), d.getHours(), d.getMinutes(), d.getSeconds());
					VInt(Std.int((d.getTime() - wall) / 60000));
				default: throw new Unsupported('Unsupported Date.$name');
			}
	}
}
