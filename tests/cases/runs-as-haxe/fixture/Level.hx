enum abstract Level(Int) to Int {
	var Low = 1;
	var High = 2;
	public static var steps = 3;
	public static function next(l:Level):Level return l == Low ? High : Low;
	public inline function text():String return "level " + this;
}
