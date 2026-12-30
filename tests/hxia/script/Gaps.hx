class Kid extends HostBase
{
	public var log:String;
	public var hits:Int;

	public function new()
	{
		log = "a";
		super("kid");
		log += "z" + hits;
	}

	override public function started():Void
	{
		log = log + "s";
		hits++;
	}

	override public function extra():String
	{
		return "script";
	}

	override public function add(by:Int):Int
	{
		return super.add(by * 10) + 1;
	}

	public function own():String
	{
		return name + count;
	}
}

class Grandkid extends Kid
{
	override public function extra():String
	{
		return "grand " + super.extra();
	}

	override public function hello():String
	{
		return "[" + super.hello() + "]";
	}
}

class Hammer implements HostTool
{
	var load:Float;

	public function new(load:Float)
	{
		this.load = load;
	}

	public function use(times:Int):String
	{
		return [for (i in 0...times) "bang"].join(" ");
	}

	public function weight():Float
	{
		return load;
	}
}

class KidTool extends HostBase implements HostTool
{
	public function new()
	{
		super("tool");
	}

	public function use(times:Int):String
	{
		return name + times;
	}

	public function weight():Float
	{
		return count;
	}
}

class Counter
{
	public var n:Int;
	public var f:Float;
	public var b:Bool;
	public var s:String;
	public var late:Int;

	public static var total:Int;
	public static var rate:Float;

	public function new()
	{
		late = peek();
	}

	public function peek():Int
	{
		return n + 7;
	}
}

class Deep extends Counter
{
	public var m:Int;

	public function new()
	{
		super();
		m += 2;
	}

	override public function peek():Int
	{
		return m + 100;
	}
}

class Plain
{
	public var x:Int = 4;
	public var act:Int->Int;
	public var size(get, set):Int;

	public function new()
	{
		act = function(v) return v + x;
	}

	function get_size():Int return x * 2;

	function set_size(v:Int):Int return x = v;

	public function bump():Int return ++x;

	public function later():Void->Int
	{
		return function() return x + bump();
	}

	public function toString():String return "Plain" + x;
}

enum Mood
{
	Calm;
	Angry(why:String, much:Int);
}

class Order
{
	public static var first:Int = Late.value + 1;
	public static var second:String = "" + third;
	public static var third:Float = 2.5;
}

class Late
{
	public static var value:Int = 5;
}

class Oops extends haxe.Exception
{
	public var code:Int;

	public function new(text:String, code:Int)
	{
		super(text);
		this.code = code;
	}
}

class Gaps
{
	static function big(v:Int):Int return v;
	static function dyn(v:Dynamic):Dynamic return v;
	static function half(v:Float):Int return Std.int(v);
	static function takes(v:Int):String return "" + (v + 1);
	static function takesFloat(v:Float):String return "" + (v + 0.5);
	static function opt(a:Int = 5, ?b:Int, c:String = "c"):String return a + "|" + b + "|" + c;

	// Int arithmetic wraps at 32 bits
	public static function wrapAdd():String return "" + (big(2147483647) + big(1));
	public static function wrapEdge():String return "" + (big(2147483646) + big(1));
	public static function wrapSub():String return "" + (big(-2147483647) - big(2));
	public static function wrapMul():String return "" + (big(65537) * big(65537));
	public static function wrapNeg():String return "" + (-big(-2147483648));
	public static function wrapLocal():String { var i = big(2147483647); i++; var j = i; j -= 1; var k = big(65536); k *= k; return i + " " + j + " " + k; }
	public static function wrapField():String { var c = new Counter(); c.n = big(2147483647); c.n += 2; var o = c.n++; --c.n; return c.n + " " + o; }
	public static function wrapStatic():String { Counter.total = big(2147483647); Counter.total++; var r = "" + Counter.total; Counter.total = 0; return r; }
	public static function wrapArray():String { var a = [big(2147483647), 5]; a[0] += 1; a[1]++; var i = 0; a[i++] -= 1; return a.join(",") + i; }
	public static function wrapHash():String { var h = 5381; for (i in 0...20) h = h * 33 + i; return "" + h; }
	public static function wrapHost():String return "" + (HostUtil.big() + 1) + " " + (HostUtil.level + big(2147483647));
	public static function noWrapFloat():String { var f:Float = big(2147483647); return "" + (f + 1); }
	public static function shifts():String return (big(-8) >>> 28) + " " + (big(-8) >> 1) + " " + (big(1) << 31) + " " + (~big(5));
	public static function divide():String return (big(7) / big(2)) + " " + (big(7) % big(4)) + " " + Std.int(big(-7) / 2) + " " + (big(-7) % 4);

	// First values of fields
	public static function first():String { var c = new Counter(); c.n++; return c.n + " " + c.f + " " + c.b + " " + c.s; }
	public static function firstEarly():String { var d = new Deep(); return d.late + " " + d.m + " " + d.n; }
	public static function firstStatic():String return Counter.rate + " " + Counter.total;
	public static function firstEmpty():String { var c:Counter = Type.createEmptyInstance(Counter); return c.n + " " + c.f + " " + c.b; }

	// A null or missing value read as a number is 0
	public static function nullInt():String { var d:Dynamic = dyn(null); var i:Int = d; return "" + (i + 1); }
	public static function nullFloat():String { var d:Dynamic = dyn(null); var f:Float = d; return "" + (f + 1); }
	public static function nullBool():String { var d:Dynamic = dyn(null); var b:Bool = d; return "" + b; }
	public static function nullArg():String return takes(dyn(null)) + " " + takesFloat(dyn(null));
	public static function missingMap():String { var m = new Map<String, Int>(); var i:Int = m.get("no"); return "" + (i + 1) + (m.get("no") == null); }
	public static function missingItem():String { var a = [1, 2]; var i:Int = a[big(5)]; var f = [1.5]; var g:Float = f[big(3)]; return "" + (i + 1) + " " + (g + 1); }
	public static function missingField():String { var o:Dynamic = {a: 1}; var i:Int = o.b; return "" + i + " " + o.b; }
	public static function toInt():String return half(-7.9) + " " + half(7.9);
	public static function defaults():String return opt() + " " + opt(1, 2, "x") + " " + opt(7, null, "y");

	// Classes that extend a host class
	public static function kid():String return new Kid().hello();
	public static function kidFields():String { var k = new Kid(); k.count++; return k.own() + " " + k.log + " " + k.hits; }
	public static function kidSuper():String return "" + new Kid().add(2);
	public static function kidDeep():String { var g = new Grandkid(); return g.hello() + " " + g.add(1) + " " + g.log; }
	public static function kidIs():String { var k:Dynamic = new Grandkid(); return Std.isOfType(k, Kid) + " " + Std.isOfType(k, HostBase) + " " + Std.isOfType(k, HostTool) + " " + Std.isOfType(k, Counter) + " " + Std.isOfType(dyn(new HostBase("h")), Kid); }
	public static function kidType():String { var k:Dynamic = new Grandkid(); var c = Type.getClass(k); return Type.getClassName(c) + " " + Type.getClassName(Type.getSuperClass(c)) + " " + Type.getClassName(Type.getSuperClass(Type.getSuperClass(c))); }
	public static function kidHost():String return HostUtil.describe(new Kid()) + " " + HostUtil.describe(new KidTool());
	public static function kidBack():String { var k = new Kid(); HostUtil.keep(k); k.count = 9; var b = HostUtil.get(); return (b == k) + " " + b.count + " " + b.hello() + " " + k.same(b) + " " + Std.isOfType(b, Kid); }
	public static function kidReflect():String { var k:Dynamic = new Kid(); Reflect.setField(k, "count", 12); return Reflect.field(k, "count") + " " + Reflect.field(k, "hits") + " " + Reflect.callMethod(k, Reflect.field(k, "hello"), []) + " " + Reflect.hasField({log: 1}, "log"); }
	public static function kidMake():String { var k:Kid = Type.createInstance(Kid, []); return k.hello(); }
	public static function kidDynamic():String { var k:Dynamic = new Kid(); k.count = 5; return k.hello() + k.count + k.add(1); }
	public static function kidMethod():String { var k = new Kid(); var f = k.hello; k.name = "later"; return f() + " " + Reflect.compareMethods(k.hello, k.hello); }

	// Host interfaces
	public static function tool():String return HostUtil.work(new Hammer(1.5)) + " " + HostUtil.work(new KidTool());
	public static function toolIs():String { var h:Dynamic = new Hammer(1); var t:HostTool = h; return Std.isOfType(h, HostTool) + " " + Std.isOfType(h, HostBase) + " " + t.use(1) + " " + Std.isOfType(dyn(new KidTool()), HostTool); }

	// Host enums
	public static function shape():String return HostUtil.area(Box(3, 4)) + " " + HostUtil.area(Dot) + " " + HostUtil.area(Pair(Box(1, 2), Box(2, 3)));
	public static function shapeBack():String return switch (HostUtil.box(5, 6)) { case Box(w, h): "box " + (w + h); case Dot: "dot"; case Pair(_, _): "pair"; }
	public static function shapeSame():String return (HostUtil.dot() == Dot) + " " + Type.enumEq(HostUtil.box(1, 2), HostShape.Box(1, 2)) + " " + Type.enumConstructor(HostShape.Box(1, 2)) + " " + Std.string(HostShape.Box(1, 2));
	public static function mood():String { var l:Array<Mood> = [Calm, Angry("rain", 3)]; return [for (m in l) switch (m) { case Calm: "calm"; case Angry(w, n): w + (n + 1); }].join(" ") + " " + l.join(";"); }

	// Errors across the seam
	public static function caught():String { try { throw "x"; } catch (e:haxe.Exception) return "caught " + e.message; return "no"; }
	public static function caughtHost():String { try { HostUtil.fail("broken"); } catch (e:String) return "string " + e; return "no"; }
	public static function caughtAny():String { try { HostUtil.fail("broken"); } catch (e:Dynamic) return "any " + e; return "no"; }
	public static function caughtByHost():String return HostUtil.run(function() throw "mine");
	public static function caughtThrough():String { try { HostUtil.pass(function() throw new Counter()); } catch (e:Counter) return "counter " + e.late; return "no"; }
	public static function caughtOrder():String { var r = ""; for (v in ([1, "s", 2.5, true] : Array<Dynamic>)) try { throw v; } catch (e:Int) r += "int " catch (e:String) r += "string " catch (e:Dynamic) r += "other "; return r; }

	// Closures, control flow and values
	public static function closures():String { var fs = []; for (i in 0...3) { var k = i * 10; fs.push(function() return k); } return [for (f in fs) f()].join(","); }
	public static function closureThis():String { var p = new Plain(); var f = p.later(); return f() + " " + f() + " " + p.act(1); }
	public static function closureHost():String { var seen = 0; var s = HostUtil.each(function(i) { seen += i; return i * 2; }); return s + " " + seen; }
	public static function loops():String { var r = ""; for (i in 0...6) { switch (i) { case 1: continue; case 4: break; default: r += i; } r += "."; } var n = 0; do { n++; if (n == 2) continue; r += n; } while (n < 4); return r; }
	public static function words():String { var r = ""; for (w in ["a", "bb", null, "c"]) r += switch (w) { case "a": 1; case "bb", "c": 2; case null: 0; default: 9; }; return r; }
	public static function map():String { var m = new Map<String, Int>(); m.set("a", 1); m["b"] = 2; var s = 0; for (v in m) s += v; return "" + s + m.exists("c"); }
	public static function maps():String { var m = new Map<Int, String>(); m[3] = "c"; var o = new haxe.ds.ObjectMap<Plain, Int>(); var p = new Plain(); o.set(p, 8); var f = new Map<String, Float>(); f["x"] = 1.5; return m[3] + m[4] + (o.get(p) + 1) + (f["x"] * 2) + m.remove(3) + m.remove(3); }
	public static function boxed():String { var a:Array<Dynamic> = [1, 2.5, "s", null, true]; return a.join("|") + a.length; }
	public static function arrays():String { var a = [3, 1, 2]; a.sort(function(x, y) return x - y); a.insert(1, 9); a.remove(2); var b = a.copy(); b.reverse(); return a + " " + b + " " + a.indexOf(9) + " " + b.slice(1) + " " + b.splice(0, 2) + " " + b.concat([7]) + " " + a.contains(3) + " " + b.pop() + b.length; }
	public static function strings():String { var s = "Hello"; return s.charAt(1) + s.charCodeAt(1) + s.substr(1, 2) + s.substr(-2) + s.substring(1, 3) + s.indexOf("l") + s.lastIndexOf("l") + s.toUpperCase() + s.split("l").length + (s.charCodeAt(9) == null) + StringTools.fastCodeAt(s, 0); }
	public static function nullText():String { var s:String = null; var p:Plain = null; return "a" + s + p + dyn(null) + new Plain() + [1, 2]; }
	public static function property():String { var p = new Plain(); p.size = 6; p.size += 1; return p.size + " " + p.x + " " + p.bump(); }
	public static function dynamics():String { var a:Dynamic = dyn(3); var b:Dynamic = dyn(4); var s:Dynamic = dyn("s"); return (a + b) + " " + (a * b) + " " + (s + a) + " " + (a < b) + " " + (a == 3) + " " + s.length + " " + s.charAt(0); }
	public static function anon():String { var o:Dynamic = {x: 1, f: function(v:Int) return v * 2}; o.x += 4; o.y = "n"; return o.x + " " + o.f(4) + " " + o.y + " " + HostUtil.names(o); }
	public static function maths():String return Math.floor(-1.5) + " " + Math.ceil(1.2) + " " + Math.round(2.5) + " " + Math.max(1, 2) + " " + Math.abs(-3) + " " + Math.isNaN(Math.NaN) + " " + Math.fround(2.4) + " " + Math.ffloor(2.6) + " " + Math.sqrt(16);
	public static function types():String return Std.isOfType(dyn(1), Int) + " " + Std.isOfType(dyn(1.5), Int) + " " + Std.isOfType(dyn(1), Float) + " " + Std.isOfType(dyn("s"), String) + " " + Std.isOfType(dyn([]), Array) + " " + Type.getClassName(Type.getClass(dyn(new Counter())));
	public static function buffer():String { var b = new StringBuf(); b.add("a"); b.addChar(98); b.add(3); b.addSub("xyz", 1, 1); return b.toString() + b.length; }
	public static function bytes():String { var b = haxe.io.Bytes.alloc(4); b.set(0, 300); b.set(1, 7); b.setInt32(0, 258); var o = new haxe.io.BytesBuffer(); o.addByte(65); o.addString("bc"); return b.get(0) + " " + b.get(1) + " " + b.toHex() + " " + o.getBytes().toString(); }

	// A Dynamic stored as a number
	static function attempt(f:Void->Dynamic):String { try { return "" + f(); } catch (e:Dynamic) return "threw " + e; }
	public static function floatOf():String return [for (v in ([3, 2.5, "7", "x", true, null, {a: 1}, new Plain(), [1], Calm] : Array<Dynamic>)) attempt(function() { var f:Float = v; return f; })].join(";");
	public static function intOf():String return [for (v in ([3, 2.5, -2.5, "7", "x", true, null, {a: 1}, new Plain(), [1], 4294967297.0] : Array<Dynamic>)) attempt(function() { var i:Int = v; return i; })].join(";");
	public static function boolOf():String return [for (v in ([3, 0, 2.5, "7", "", true, false, null, new Plain()] : Array<Dynamic>)) attempt(function() { var b:Bool = v; return b; })].join(";");
	public static function castFloat():String return [for (v in ([3, 2.5, "7", true, null, new Plain()] : Array<Dynamic>)) attempt(function() { var f:Float = cast(v, Float); return f; })].join(";");
	public static function castInt():String return [for (v in ([3, 2.5, 4.0, "7", true, null, new Plain()] : Array<Dynamic>)) attempt(function() { var i:Int = cast(v, Int); return i; })].join(";");
	public static function castText():String return [for (v in (["a", 3, null, new Plain()] : Array<Dynamic>)) attempt(function() { var t:String = cast(v, String); return t; })].join(";");
	public static function castClass():String return [for (v in ([new Plain(), null, new Counter(), "s", new Kid()] : Array<Dynamic>)) attempt(function() { var p:Plain = cast(v, Plain); return p == null ? "null" : "plain"; })].join(";");
	public static function castHost():String return [for (v in ([new Kid(), null, new Counter(), new HostBase("b")] : Array<Dynamic>)) attempt(function() { var p:HostBase = cast(v, HostBase); return p == null ? "null" : p.name; })].join(";");
	public static function textOf():String return [for (v in ([3, "s", null, new Plain(), [1]] : Array<Dynamic>)) attempt(function() { var t:String = v; return t + "!"; })].join(";");
	public static function dynSums():String { var n:Dynamic = dyn(null), i:Dynamic = dyn(3), f:Dynamic = dyn(1.5), s:Dynamic = dyn("a"), p:Dynamic = dyn(new Plain()), b:Dynamic = dyn(true); return [attempt(function() return n + i), attempt(function() return i + f), attempt(function() return s + n), attempt(function() return n + s), attempt(function() return p + s), attempt(function() return b + i), attempt(function() return p + i), attempt(function() return i - n), attempt(function() return s * i), attempt(function() return i * f), attempt(function() return i % dyn(2)), attempt(function() return i / dyn(2)), attempt(function() return -i), attempt(function() return n + n), attempt(function() return b + b)].join(";"); }
	public static function mapWalk():String { var m = new Map<Int, String>(), t = new Map<String, Int>(), out = []; m.set(3, "c"); t.set("k", 9); var it = m.iterator(); while (it.hasNext()) out.push(it.next()); for (v in t) out.push("" + v); var walk:Iterator<Int> = t.iterator(); while (walk.hasNext()) out.push("" + (walk.next() + 1)); var any:Dynamic = m.keys(); while (any.hasNext()) out.push("" + any.next()); return out.join(";"); }
	public static function dynMixed():String { var n:Dynamic = dyn(null), s:Dynamic = dyn("a"), p:Dynamic = dyn(new Plain()), b:Dynamic = dyn(true), one = unit(), half = unit() / 2, t = "" + unit(); return ([attempt(function() return n + one), attempt(function() return n + half), attempt(function() return s + one), attempt(function() return s + half), attempt(function() return p + one), attempt(function() return b + one), attempt(function() return n + t), attempt(function() return one + n), attempt(function() return one + b), attempt(function() return half + s), n < one, n > -one, n == 0, n >= 0, one > n, b == true, b == false, s == t, dyn(7) == t, dyn(7) == one, n == t] : Array<Dynamic>).join(";"); }
	static function unit():Int return 1;
	public static function dynTests():String { var n:Dynamic = dyn(null), i:Dynamic = dyn(3), f:Dynamic = dyn(3.0), s:Dynamic = dyn("a"), p:Dynamic = dyn(new Plain()); return [n == i, i == f, n < i, i < dyn(4), s < dyn("b"), i > 2.5, i >= f, s == "a", n == dyn(null), p == p, i != f, dyn(true) == true, dyn(1) == dyn("1"), dyn(0) == dyn(false), dyn("") == dyn(0)].join(";"); }
	public static function nullUse():String { var p:Plain = null, a:Array<Int> = null, s:String = null, d:Dynamic = null; return [attempt(function() return p.x), attempt(function() return p.bump()), attempt(function() return a.length), attempt(function() return a[0]), attempt(function() return s.length), attempt(function() return s.charAt(0)), attempt(function() return d.x), attempt(function() return d.f())].join(";"); }
	public static function printed():String return [0.1 + 0.2, 1 / 3, 1e21, 1e-7, 100000000000000000000.0, 123456789.125, -0.0, 5e-324, 1.7976931348623157e308, 1 / 0.0, -1 / 0.0, 3.0].join(";") + " " + (0.1 + 0.2) + " " + 1e21;
	public static function bigInts():String return [Std.int(1e10), Std.int(-1e10), Std.int(2147483648.0), Std.int(Math.NaN)].join(";");

	// An item past the end, and what a class without a toString prints and holds
	public static function missingNull():String { var a = [1], n:Array<Null<Int>> = [1], s = ["s"], d:Array<Dynamic> = [2]; return "" + a[big(5)] + " " + n[big(5)] + " " + (n[big(5)] == null) + " " + (s[big(2)] == null) + " " + (d[big(1)] == null) + " " + d[big(1)] + " " + a.length; }
	public static function plainText():String return "" + new Counter() + Std.string(new Deep()) + [new Counter()];
	public static function fieldsOf():String { var l = Reflect.fields(new Counter()); l.sort(Reflect.compare); return l.join(","); }
	// Names that are whole numbers, which js would list first and in the order of their size
	public static function fieldOrder():String { var o:Dynamic = {}; for (n in ["b", "10", "a", "2", "c", "01", "1"]) Reflect.setField(o, n, n); var first = Reflect.fields(o).join(","); Reflect.deleteField(o, "10"); Reflect.setField(o, "a", 1); Reflect.setField(o, "10", 2); return first + " " + Reflect.fields(o).join(",") + " " + Reflect.fields(Reflect.copy(o)).join(",") + " " + Reflect.fields({"z": 1, "3": 2, "y": 3, "1": 4}).join(","); }
	public static function dynText():String { var t = "" + unit(); return [dyn(1) == t, dyn("1") == t, dyn(true) == "true", dyn(null) == t, t == dyn(1), t != dyn(1.0), dyn("a") != "a"].join(";"); }
	public static function bigText():String return [1e14, 1e15, 1e16, 1e17, 123456789012345678.0, 999999999999999.0, 9999999999999998.0, 99999999999999980.0, 123456789012345.67, 1e-4, 1e-5, 0.000123, 0.0000123, 1.5e-7, -1e17, 1e100].join(";");
	public static function dynOrder():String return [dyn(true) > dyn(0), dyn("a") < dyn(1), dyn("10") < dyn(9), dyn("10") > 9.0, dyn(true) < 2.0, dyn(new Plain()) > 1.0].join(";");
	public static function anonText():String { var o:Dynamic = {a: 1}; return "" + o + {b: "x", c: [1, 2], d: {e: null}} + dyn(function() return 1); }
	public static function hostText():String return "" + new HostBase("b") + new Hammer(2) + Std.string(Mood) + Std.string(Plain);
	public static function loopVars():String { var fs = [], i = 0; while (i < 3) { var k = i * 10; fs.push(function() return k++); i++; } return [for (f in fs) f() + f()].join(","); }
	public static function staticEarly():String return Order.first + " " + Order.second + " " + Order.third;
	public static function int64():String { var a = haxe.Int64.make(big(1), big(2)), b = a + big(5), c = b * a; return a.low + " " + b.low + " " + b.high + " " + haxe.Int64.toStr(c) + " " + haxe.Int64.toInt(haxe.Int64.ofInt(big(-7))) + " " + (b > a); }

	// Host types a script only uses
	public static function toolOnly():String { var h:Dynamic = new Hammer(1.5); var t:HostTool = cast(h, HostTool); return HostUtil.work(new Hammer(1.5)) + " " + t.use(1) + " " + Std.isOfType(h, HostTool) + " " + Std.isOfType(h, HostBase) + " " + Std.isOfType(dyn(new Counter()), HostTool); }
	public static function castOwn():String return [for (v in ([new Plain(), null, new Counter(), "s", new Deep()] : Array<Dynamic>)) attempt(function() { var p:Counter = cast(v, Counter); return p == null ? "null" : "counter"; })].join(";");
	public static function castUsed():String return [for (v in ([null, new Counter(), new HostBase("b")] : Array<Dynamic>)) attempt(function() { var p:HostBase = cast(v, HostBase); return p == null ? "null" : p.name; })].join(";");
	public static function shapeMake():String { var f = HostShape.Box; return HostUtil.area(f(2, 3)) + " " + f(1, 2); }
	public static function shapeCall():String return HostUtil.stretch(function(s) return switch (s) { case Box(w, h): Pair(Box(w * 2, h), s); case o: o; });
	// The value of `x--` and `x++` is the one before, wherever x lives
	static var kept:Int = 5;
	public static function stepped():String
	{
		var a = 10, f = 1.5, l = [1, 1 << 30], o = {n: 3}, low = 1 << 31, high = 0x7fffffff;
		var out = [a--, a++, a, --a, ++a, l[0]--, l[0], l[1]++, o.n--, o.n++, kept--, kept, low--, low, high++, high];
		return out.join(" ") + " " + (f--) + " " + (f++) + " " + f + " " + 255 * l[0]--;
	}
	public static function beforeSuper():String return [for (w in 0...4) new Branched(w).show()].join("; ") + "; " + new Marked(true).show() + "; " + new Marked(false).show();
	public static function hostCount():String { var b = new HostBase("b"); b.count += 2; b.add(1); return b.count + " " + b.hello() + " " + (b.count == 6); }
	public static function ownError():String { try { throw new Oops("bad", 3); } catch (e:Oops) return e.message + e.code + " " + Std.isOfType(e, haxe.Exception); return "no"; }
	public static function ownErrorAny():String { try { throw new Oops("bad", 3); } catch (e:haxe.Exception) return e.message + " " + Std.isOfType(e, Oops); return "no"; }

	// What Lime inlines into a script for its typed arrays: functions on the memory of a Bytes
	public static function memory():String { var b = haxe.io.Bytes.alloc(40), d = b.getData(); untyped { __global__.__hxcpp_memory_set_byte(d, 0, big(511)); __global__.__hxcpp_memory_set_byte(d, 1, big(-2)); __global__.__hxcpp_memory_set_i16(d, 2, big(-3)); __global__.__hxcpp_memory_set_ui16(d, 4, big(70000)); __global__.__hxcpp_memory_set_i32(d, 6, big(-5)); __global__.__hxcpp_memory_set_ui32(d, 10, big(-6)); __global__.__hxcpp_memory_set_float(d, 16, 1.5 * big(3)); __global__.__hxcpp_memory_set_double(d, 24, -0.1 * big(3)); } var l:Array<Dynamic> = [for (i in 0...14) (untyped __global__.__hxcpp_memory_get_byte(d, i) : Int)]; untyped { l.push(__global__.__hxcpp_memory_get_i16(d, 2)); l.push(__global__.__hxcpp_memory_get_ui16(d, 2)); l.push(__global__.__hxcpp_memory_get_ui16(d, 4)); l.push(__global__.__hxcpp_memory_get_i32(d, 6)); l.push(__global__.__hxcpp_memory_get_ui32(d, 10)); l.push(__global__.__hxcpp_memory_get_float(d, 16)); l.push(__global__.__hxcpp_memory_get_double(d, 24)); } return l.join(" ") + " " + b.get(0) + " " + b.getInt32(6) + " " + b.getDouble(24); }

	public static function classNames():String return [for (n in ["Plain", "NoSuch", "", "9_Impl_", "no such_Impl_", "no-such_Impl_", "no..such_Impl_"]) Type.resolveClass(n) != null].join(" ");

	public static function names():Array<String>
	{
		return "wrapAdd wrapEdge wrapSub wrapMul wrapNeg wrapLocal wrapField wrapStatic wrapArray wrapHash wrapHost noWrapFloat shifts divide first firstEarly firstStatic firstEmpty nullInt nullFloat nullBool nullArg missingMap missingItem missingField toInt defaults kid kidFields kidSuper kidDeep kidIs kidType kidHost kidBack kidReflect kidMake kidDynamic kidMethod tool toolIs shape shapeBack shapeSame mood caught caughtHost caughtAny caughtByHost caughtThrough caughtOrder closures closureThis closureHost loops words map maps boxed arrays strings nullText property dynamics anon maths types buffer bytes floatOf intOf boolOf castFloat castInt castText castClass castHost textOf mapWalk dynSums dynMixed dynTests nullUse printed bigInts missingNull plainText fieldsOf fieldOrder dynText bigText dynOrder anonText hostText loopVars staticEarly int64 toolOnly castOwn castUsed shapeMake shapeCall hostCount ownError ownErrorAny stepped beforeSuper memory classNames".split(" ");
	}

	public static function one(name:String):String
	{
		return Reflect.callMethod(null, Reflect.field(Gaps, name), []);
	}

	static function main():Void {}
}

// What a class sets before it calls its super constructor stays set, whichever way it gets there
class Rooted
{
	public var a:Int;
	public var b:Float;
	public var c:Bool;
	public var word:String;
	public var sum:Int;
	public function new() {}
	function mark():Void { a = 7; b = 1.5; }
	public function show():String return a + " " + b + " " + c + " " + word + " " + sum;
}

class Branched extends Rooted
{
	public function new(way:Int)
	{
		if (way == 0)
		{
			super();
			a++;
			mark();
		}
		else if (way == 1)
		{
			a = 3;
			word = "early";
			super();
			b = 2.5;
		}
		else if (way == 3)
		{
			sum += 4;
			super();
		}
		else super();
		if (way == 2) c = true;
	}
}

// Apart from the classes above, since a method called early may store to any field of its base
class Markable
{
	public var a:Int;
	public var b:Float;
	public function new() {}
	function mark():Void { a = 7; b = 1.5; }
	public function show():String return a + " " + b;
}

class Marked extends Markable
{
	public function new(on:Bool) { if (on) mark(); super(); }
}
