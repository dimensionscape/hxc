// Functions of the page that take any number of arguments, called and overridden by the application's own
// script (HostBuilder.direct)
class ManyKid extends HostBase
{
	public function new() { super("many"); }
	override public function total(tag:String, ...of:Int):String return "kid" + of.length + super.total(tag, ...of);
	override public function gather(...all:Dynamic):String return "own" + all.length + Std.string(all.toArray());
	public function mine():String return total("m", 1) + " " + this.gather("g", 2) + " " + super.gather(3);
}

class Taker implements HostTakes
{
	public function new() {}
	public function take(at:Int, ...names:String):String return at + names.toArray().join("/") + names.length;
}

class MoreMany extends HostMany { public function new() super("x", "y", "z"); }
class SameMany extends HostMany {}

class Lists
{
	public static function restHost():String { var h = new HostBase("r"), l = [7, 8]; return [h.total("a", 1, 2, 3), h.total("b"), h.total("c", ...l), h.gather(l), h.gather(l, "x"), h.gather(), h.gather(null), "" + HostUtil.sum(4, 5), "" + HostUtil.sum(...l), HostUtil.listed(l)].join(" "); }
	public static function restOwn():String return new HostBase("r").totals();
	public static function restOver():String { var k = new ManyKid(), b:HostBase = k; return [k.total("a", 1, 2), k.gather([3]), k.mine(), b.total("b", 4), b.gather(5, 6), k.totals(), restKid(k), new MoreMany().names, new SameMany("c").names].join(" "); }
	static function restKid(k:ManyKid):String { var d:Dynamic = k, o = k.gather; return [d.total("b", [4]), d.gather([5, 6]), Reflect.callMethod(k, Reflect.field(k, "gather"), [["d"]]), o("x", 1)].join(" "); }
	public static function restByName():String
	{
		var h = new HostBase("r"), d:Dynamic = h, u:Dynamic = HostUtil;
		return [d.total("a", [1, 2]), d.gather([[3]]), Reflect.callMethod(h, Reflect.field(h, "total"), ["c", [7, 8]]),
			"" + u.sum([9, 1]), "" + Reflect.callMethod(u, Reflect.field(u, "sum"), [[2, 3]])].join(" ");
	}
	public static function restValue():String
	{
		var h = new HostBase("r"), f = h.total, g = HostUtil.sum, l = HostUtil.listed;
		return [f("a", 1, 2), "" + g(3, 4), l(5, 6), "" + Reflect.compareMethods(f, h.total), "" + Reflect.compareMethods(f, h.gather)].join(" ");
	}
	public static function restNew():String return [new HostMany("a", "b").names, new HostMany().names, (Type.createInstance(HostMany, [["d", "e"]]) : HostMany).names].join(" ");
	public static function restFace():String { var t:HostTakes = new Taker(); return t.take(1, "a", "b") + " " + new Taker().take(2) + " " + HostUtil.takes(t); }

	public static function names():Array<String>
		return "restHost restOwn restOver restByName restValue restNew restFace".split(" ");

	static function main() {}
}
