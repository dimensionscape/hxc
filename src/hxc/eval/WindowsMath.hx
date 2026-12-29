package hxc.eval;

/**
	The interpreter's Math functions on Windows, where their last digits depend on the C library.

	sin and cos follow the x87 fsin and fcos instructions. Those reduce the argument by a pi of 66 bits, so
	near a multiple of pi/2 the answer is not the closest double: Math.cos(Math.PI / 2) is
	6.1230317691118863e-17. An argument of 2^63 or more is first taken modulo twice the 64-bit pi. The value
	is computed over pairs of doubles and rounded the way the 80-bit result is.

	tan and the inverse functions are msvcrt.dll's, which the C library this program is built with does not
	always agree with in the last place.
**/
@:cppFileCode('
#ifdef _WIN32
#include <windows.h>
#endif
static double hxc_msvcrt(int op, double x) {
#ifdef _WIN32
	typedef double (__cdecl *Fn)(double);
	static const char *names[4] = {"tan", "asin", "acos", "atan"};
	static Fn fns[4];
	if (!fns[op]) {
		HMODULE lib = LoadLibraryW(L"msvcrt.dll");
		if (lib) fns[op] = (Fn)GetProcAddress(lib, names[op]);
	}
	if (fns[op]) return fns[op](x);
#endif
	return op == 0 ? tan(x) : op == 1 ? asin(x) : op == 2 ? acos(x) : atan(x);
}
')
class WindowsMath {
	/** The digits of r, 24 bits each and lowest first, and the quotient's last two bits. **/
	var r0:Int = 0;
	var r1:Int = 0;
	var r2:Int = 0;
	var q:Int = 0;

	/** Below 2^-32 the next term of the series is under half a unit of the 64-bit significand. **/
	static inline final tiny = 1.0 / 4294967296.0;

	function new() {}

	public static function sin(x:Float):Float {
		if (Math.isNaN(x) || Math.abs(x) < tiny) return x;
		if (!Math.isFinite(x)) return Math.NaN;
		var a = reduce(x);
		var v = a.q & 1 == 0 ? sinPair(a.v) : cosPair(a.v);
		return round((a.q & 2 != 0) != (x < 0) ? neg(v) : v);
	}

	public static function cos(x:Float):Float {
		if (Math.isNaN(x)) return x;
		if (!Math.isFinite(x)) return Math.NaN;
		if (Math.abs(x) < tiny) return 1;
		var a = reduce(x);
		var v = a.q & 1 == 0 ? cosPair(a.v) : sinPair(a.v);
		return round(((a.q + 1) & 2 != 0) ? neg(v) : v);
	}

	public static function tan(x:Float):Float
		return #if cpp untyped __cpp__("hxc_msvcrt(0, {0})", x) #else Math.tan(x) #end;

	public static function asin(x:Float):Float
		return #if cpp untyped __cpp__("hxc_msvcrt(1, {0})", x) #else Math.asin(x) #end;

	public static function acos(x:Float):Float
		return #if cpp untyped __cpp__("hxc_msvcrt(2, {0})", x) #else Math.acos(x) #end;

	public static function atan(x:Float):Float
		return #if cpp untyped __cpp__("hxc_msvcrt(3, {0})", x) #else Math.atan(x) #end;

	/** log, exp and pow hand a NaN back as it came, and the log of a negative is a NaN with no sign. **/
	public static function log(x:Float):Float
		return Math.isNaN(x) ? x : x < 0 ? Math.NaN : Math.log(x);

	public static function exp(x:Float):Float
		return Math.isNaN(x) ? x : Math.exp(x);

	public static function pow(x:Float, y:Float):Float
		return Math.isNaN(x) && y != 0 ? x : Math.pow(x, y);

	/** |x| less the nearest multiple of pi/2, exactly, and which multiple it was modulo 4. **/
	static function reduce(x:Float):{v:Pair, q:Int} {
		x = Math.abs(x);
		if (x < 0.78) return {v: new Pair(x, 0), q: 0};
		var bits = haxe.io.FPHelper.doubleToI64(x);
		var exp = (bits.high >>> 20) - 1075;
		var m2 = (bits.high >> 16) & 0xf | 0x10;
		var m1 = ((bits.high & 0xffff) << 8) | (bits.low >>> 24);
		var m0 = bits.low & 0xffffff;
		var r = new WindowsMath();
		var negative = false;
		if (x >= 9223372036854775808.0) {
			// The remainder by twice the 64-bit pi, whose significand is C90FDAA22168C235 in units of
			// 2^-61.
			r.remainder(m2, m1, m0, exp + 61, 0xc90f, 0xdaa221, 0x68c235);
			negative = r.nearest(0xc90f, 0xdaa221, 0x68c235);
			m2 = r.r2;
			m1 = r.r1;
			m0 = r.r0;
			exp = -61;
			r = new WindowsMath();
		}
		// pi/2 is C90FDAA22168C234C in units of 2^-67.
		r.remainder(m2, m1, m0, exp + 67, 0xc90fd, 0xaa2216, 0x8c234c);
		if (r.nearest(0xc90fd, 0xaa2216, 0x8c234c)) {
			negative = !negative;
			r.q = negative ? r.q + 1 : -(r.q + 1);
		} else if (negative) r.q = -r.q;
		var unit = 1.0 / 147573952589676412928.0;
		var v = sum(r.r2 * 281474976710656.0 * unit, (r.r1 * 16777216.0 + r.r0) * unit);
		return {v: negative ? neg(v) : v, q: r.q & 3};
	}

	/** r = m * 2^zeros mod n, one bit of the dividend at a time. **/
	function remainder(m2:Int, m1:Int, m0:Int, zeros:Int, n2:Int, n1:Int, n0:Int):Void {
		for (i in 0...72 + zeros) {
			var bit = if (i >= 72) 0 else {
				var top = i < 24 ? m2 : i < 48 ? m1 : m0;
				(top >> (23 - i % 24)) & 1;
			}
			r0 = (r0 << 1) | bit;
			r1 = (r1 << 1) | (r0 >> 24);
			r2 = (r2 << 1) | (r1 >> 24);
			r0 &= 0xffffff;
			r1 &= 0xffffff;
			q = (q << 1) & 3;
			if (r2 > n2 || r2 == n2 && (r1 > n1 || r1 == n1 && r0 >= n0)) {
				subtractFrom(r2, r1, r0, n2, n1, n0);
				q |= 1;
			}
		}
	}

	/** Leaves the distance to the nearest multiple of n. Answers whether that is the next one up. **/
	function nearest(n2:Int, n1:Int, n0:Int):Bool {
		var d2 = r2, d1 = r1, d0 = r0;
		subtractFrom(n2, n1, n0, r2, r1, r0);
		if (r2 < d2 || r2 == d2 && (r1 < d1 || r1 == d1 && r0 < d0)) return true;
		r2 = d2;
		r1 = d1;
		r0 = d0;
		return false;
	}

	function subtractFrom(a2:Int, a1:Int, a0:Int, b2:Int, b1:Int, b0:Int):Void {
		var d0 = a0 - b0;
		var d1 = a1 - b1 - (d0 < 0 ? 1 : 0);
		r2 = a2 - b2 - (d1 < 0 ? 1 : 0);
		r1 = d1 & 0xffffff;
		r0 = d0 & 0xffffff;
	}

	static function sinPair(a:Pair):Pair
		return mul(a, series(a, 26));

	static function cosPair(a:Pair):Pair
		return series(a, 27);

	/** 1 - a^2/(k(k+1)) * (1 - a^2/((k+2)(k+3)) * ...) from the innermost factor n(n+1) out to k = 1 or 2. **/
	static function series(a:Pair, n:Int):Pair {
		var a2 = mul(a, a);
		var one = new Pair(1, 0);
		var v = one;
		while (n >= 1) {
			v = add(one, neg(div(mul(a2, v), new Pair(n * (n + 1), 0))));
			n -= 2;
		}
		return v;
	}

	/** The nearest double of the nearest 64-bit significand: a value that rounds onto a tie goes to even. **/
	static function round(v:Pair):Float {
		if (v.lo == 0 || v.hi == 0) return v.hi;
		var bits = haxe.io.FPHelper.doubleToI64(v.hi);
		if (bits.low & 1 == 0) return v.hi;
		var up = (v.lo > 0) == (v.hi > 0);
		var next = up ? bits + 1 : bits - 1;
		var other = haxe.io.FPHelper.i64ToDouble(next.low, next.high);
		var half = (other - v.hi) / 2;
		return Math.abs(v.lo) >= Math.abs(half) * (1 - 1 / 2048) ? other : v.hi;
	}

	static inline function neg(a:Pair):Pair
		return new Pair(-a.hi, -a.lo);

	static function sum(a:Float, b:Float):Pair {
		var s = a + b;
		var t = s - a;
		return new Pair(s, (a - (s - t)) + (b - t));
	}

	static function product(a:Float, b:Float):Pair {
		var p = a * b;
		var t = 134217729.0 * a;
		var ah = t - (t - a);
		var al = a - ah;
		t = 134217729.0 * b;
		var bh = t - (t - b);
		var bl = b - bh;
		return new Pair(p, ((ah * bh - p) + ah * bl + al * bh) + al * bl);
	}

	static function add(a:Pair, b:Pair):Pair {
		var s = sum(a.hi, b.hi);
		var t = sum(a.lo, b.lo);
		var u = sum(s.hi, s.lo + t.hi);
		return sum(u.hi, u.lo + t.lo);
	}

	static function mul(a:Pair, b:Pair):Pair {
		var p = product(a.hi, b.hi);
		return sum(p.hi, p.lo + (a.hi * b.lo + a.lo * b.hi));
	}

	static function div(a:Pair, b:Pair):Pair {
		var q1 = a.hi / b.hi;
		var r = add(a, neg(mul(b, new Pair(q1, 0))));
		var q2 = r.hi / b.hi;
		r = add(r, neg(mul(b, new Pair(q2, 0))));
		return add(sum(q1, q2), new Pair(r.hi / b.hi, 0));
	}
}

private class Pair {
	public final hi:Float;
	public final lo:Float;

	public inline function new(hi:Float, lo:Float) {
		this.hi = hi;
		this.lo = lo;
	}
}
