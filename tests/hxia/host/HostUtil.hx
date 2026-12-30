class HostUtil
{
	public static var kept:HostBase = null;
	public static var level:Int = 5;

	public static function twice(x:Float):Float
	{
		return x * 2;
	}

	public static function big():Int
	{
		return 2147483647;
	}

	public static function area(s:HostShape):Int
	{
		return switch (s)
		{
			case Dot: 0;
			case Box(w, h): w * h;
			case Pair(a, b): area(a) + area(b);
		}
	}

	public static function box(w:Int, h:Int):HostShape
	{
		return Box(w, h);
	}

	public static function dot():HostShape
	{
		return Dot;
	}

	public static function stretch(f:HostShape->HostShape):String
	{
		return area(f(Box(2, 5))) + " " + f(Dot);
	}

	public static function sum(...of:Int):Int
	{
		var sum = 0;
		for (i in of) sum += i;
		return sum;
	}

	public static function listed(...all:Dynamic):String
	{
		return all.length + Std.string(all.toArray());
	}

	public static function takes(t:HostTakes):String
	{
		return t.take(1, "a", "b") + " " + t.take(2) + " " + t.take(3, null);
	}

	public static function work(t:HostTool):String
	{
		return t.use(2) + " " + (t.weight() * 2);
	}

	public static function keep(b:HostBase):Void
	{
		kept = b;
	}

	public static function get():HostBase
	{
		return kept;
	}

	public static function fail(text:String):Void
	{
		throw text;
	}

	public static function run(f:Void->Void):String
	{
		try
		{
			f();
		}
		catch (e:Dynamic)
		{
			return "host caught " + Std.string(e);
		}
		return "no error";
	}

	public static function pass(f:Void->Void):Void
	{
		f();
	}

	public static function describe(o:Dynamic):String
	{
		return Type.getClassName(Type.getClass(o)) + " " + Std.isOfType(o, HostBase) + " " + Std.isOfType(o, HostTool);
	}

	public static function each(f:Int->Int):Int
	{
		var sum = 0;
		for (i in 0...4) sum += f(i);
		return sum;
	}

	public static function names(o:Dynamic):String
	{
		var l = Reflect.fields(o);
		l.sort(Reflect.compare);
		return l.join(",");
	}

	// Something a script may be handed and yet not look into
	public static function hidden():Dynamic return new HostHidden();
}
