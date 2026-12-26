package hxia.lower;

// The std classes whose members Haxe inlines into a cpp module, so the module reads fields that only
// the cpp version of the class has. A direct module gets these in their place; the page keeps its own.

// std/cpp/_std/StringBuf.hx, with js strings for its buffers
class CppStringBuf {
	public var b:Array<String> = null;
	public var charBuf:Array<Int> = null;
	public var length(get, never):Int;

	public function new() {}

	public function flush():Void {
		var s = "";
		for (c in charBuf)
			s += String.fromCharCode(c);
		charBuf = null;
		if (b == null)
			b = [s];
		else
			b.push(s);
	}

	public function get_length():Int {
		var len = charBuf == null ? 0 : charBuf.length;
		if (b != null)
			for (s in b)
				len += s == null ? 4 : s.length;
		return len;
	}

	public function add(x:Dynamic):Void {
		if (charBuf != null)
			flush();
		if (b == null)
			b = [hxia.interp.Values.text(x)];
		else
			b.push(hxia.interp.Values.text(x));
	}

	public function addSub(s:String, pos:Int, ?len:Int):Void
		add(len == null ? s.substr(pos) : s.substr(pos, len));

	public function addChar(c:Int):Void
		add(String.fromCharCode(c));

	public function toString():String {
		if (charBuf != null)
			flush();
		return b == null ? "" : b.length == 1 ? b[0] : b.join("");
	}
}

// std/haxe/io/BytesBuffer.hx as cpp has it: `b` is the array of bytes itself
class CppBytesBuffer {
	public var b:Array<Int> = [];
	public var length(get, never):Int;

	public function new() {}

	public function get_length():Int
		return b.length;

	public function addByte(byte:Int):Void
		b.push(byte & 255);

	public function add(src:haxe.io.Bytes):Void
		addBytes(src, 0, src.length);

	public function addString(v:String, ?encoding:haxe.io.Encoding):Void
		add(haxe.io.Bytes.ofString(v, encoding));

	public function addInt32(v:Int):Void {
		addByte(v);
		addByte(v >> 8);
		addByte(v >> 16);
		addByte(v >>> 24);
	}

	public function addInt64(v:haxe.Int64):Void {
		addInt32(v.low);
		addInt32(v.high);
	}

	public function addFloat(v:Float):Void
		addInt32(haxe.io.FPHelper.floatToI32(v));

	public function addDouble(v:Float):Void
		addInt64(haxe.io.FPHelper.doubleToI64(v));

	public function addBytes(src:haxe.io.Bytes, pos:Int, len:Int):Void {
		if (pos < 0 || len < 0 || pos + len > src.length)
			throw haxe.io.Error.OutsideBounds;
		for (i in pos...pos + len)
			b.push(src.get(i));
	}

	public function getBytes():haxe.io.Bytes {
		var bytes = CppBytes.ofData(b);
		b = null;
		return bytes;
	}
}

// On cpp the data of a Bytes is its array of bytes; on js it is an ArrayBuffer, which has no items
class CppBytes {
	public static function getData(b:haxe.io.Bytes):Dynamic
		return @:privateAccess b.b;

	public static function ofData(data:Dynamic):haxe.io.Bytes {
		if (js.Syntax.instanceof(data, js.lib.ArrayBuffer))
			return haxe.io.Bytes.ofData(data);
		var a:js.lib.Uint8Array = data;
		// The same bytes, not a copy, where they are a whole buffer
		if (js.Syntax.instanceof(data, js.lib.Uint8Array) && a.byteOffset == 0 && a.byteLength == a.buffer.byteLength)
			return haxe.io.Bytes.ofData(a.buffer);
		return haxe.io.Bytes.ofData(new js.lib.Uint8Array(a).buffer);
	}
}

// What a page can answer of Sys
class WebSys {
	public static dynamic function print(v:Dynamic):Void
		js.Syntax.code("console.log({0})", Std.string(v));

	public static dynamic function println(v:Dynamic):Void
		js.Syntax.code("console.log({0})", Std.string(v));

	public static function time():Float
		return js.lib.Date.now() / 1000;

	public static function cpuTime():Float
		return haxe.Timer.stamp();

	public static function args():Array<String>
		return [];

	public static function getEnv(name:String):String
		return null;

	public static function systemName():String
		return "Web";

	public static function getCwd():String
		return "/";

	public static dynamic function exit(code:Int):Void {}

	public static function sleep(seconds:Float):Void {}

	public static function stdout():haxe.io.Output
		return new WebOutput();

	public static function stderr():haxe.io.Output
		return new WebOutput();
}

// A line at a time to the console
class WebOutput extends haxe.io.Output {
	var line:Array<Int> = [];

	public function new() {}

	override public function writeByte(c:Int):Void {
		if (c != 10) {
			line.push(c);
			return;
		}
		flush();
	}

	override public function flush():Void {
		if (line.length > 0)
			WebSys.println(CppBytes.ofData(line).toString());
		line = [];
	}
}

// A page has no files
class WebFile {
	public static function getBytes(path:String):haxe.io.Bytes
		throw "[file_open," + path + "]";

	public static function getContent(path:String):String
		throw "[file_contents," + path + "]";
}
