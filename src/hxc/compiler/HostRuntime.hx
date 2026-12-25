package hxc.compiler;

/**
 * Buffer stderr until a line-ending write, flush, capacity limit or exit. Track interpreter thread
 * identities and preemption ticks; when threads remain, exit without hxcpp's static teardown.
 */
#if cpp
@:cppFileCode('
#include <atomic>
#include <chrono>
#include <mutex>
#include <thread>
#include <vector>
#include <stdio.h>
#include <stdlib.h>
#ifdef _WIN32
#include <io.h>
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#else
#include <unistd.h>
#include <sched.h>
#include <pthread.h>
#endif
// Never destroyed: a thread that writes to stderr while the process exits still finds them, where a
// destroyed mutex makes the lock throw on macOS.
static std::mutex &hxc_err_mutex = *new std::mutex();
static std::vector<char> &hxc_err_buf = *new std::vector<char>();
static bool hxc_err_atexit_set = false;
static std::atomic<int> hxc_threads_alive(0);
static std::atomic<int> hxc_exit_code(0);
static std::once_flag hxc_threads_atexit_once;
// Thread identifiers start at 1; the main thread uses 0.
static std::atomic<int> hxc_next_ident(1);
static thread_local int hxc_thread_ident = 0;
// Process-unique OS thread identity used by EvalContext.getEval.
static std::atomic<int> hxc_next_serial(1);
static thread_local int hxc_thread_serial = 0;
static int hxc_thread_serial_get() {
	if (hxc_thread_serial == 0) hxc_thread_serial = hxc_next_serial++;
	return hxc_thread_serial;
}
static std::atomic<bool> hxc_tick_running(false);
static std::atomic<int> hxc_preempt_pending(0);
static void hxc_err_flush_locked() {
	if (!hxc_err_buf.empty()) {
		fwrite(hxc_err_buf.data(), 1, hxc_err_buf.size(), stderr);
		hxc_err_buf.clear();
	}
	fflush(stderr);
}
static void hxc_err_atexit() {
	std::lock_guard<std::mutex> g(hxc_err_mutex);
	hxc_err_flush_locked();
}
static void hxc_err_write(const unsigned char* p, int n) {
	std::lock_guard<std::mutex> g(hxc_err_mutex);
	if (!hxc_err_atexit_set) {
		hxc_err_atexit_set = true;
		atexit(hxc_err_atexit);
	}
	hxc_err_buf.insert(hxc_err_buf.end(), p, p + n);
	// Flush all full 65536-byte chunks in one write/erase; retain the remainder in the buffer.
	if (hxc_err_buf.size() >= 65536) {
		size_t flush_n = (hxc_err_buf.size() / 65536) * 65536;
		fwrite(hxc_err_buf.data(), 1, flush_n, stderr);
		fflush(stderr);
		hxc_err_buf.erase(hxc_err_buf.begin(), hxc_err_buf.begin() + flush_n);
	}
}
static void hxc_err_flush() {
	std::lock_guard<std::mutex> g(hxc_err_mutex);
	hxc_err_flush_locked();
}
// Register after static destructors so this runs before them (atexit is LIFO). Flush stdout and
// stderr before terminating.
static void hxc_threads_atexit() {
	if (hxc_threads_alive.load() > 0) {
		fflush(stdout);
		hxc_err_flush();
		_exit(hxc_exit_code.load());
	}
}
// The end of the process: stdout, buffered stderr and every open stream are flushed, and the static
// teardown is skipped, because a thread still running could lock a mutex it destroyed, which aborts
// on macOS.
static void hxc_exit_flush(int code) {
	hxc_exit_code.store(code);
	fflush(stdout);
	hxc_err_flush();
	fflush(NULL);
}
static void hxc_exit_now(int code) {
	hxc_exit_flush(code);
	_exit(code);
}
static void hxc_thread_started(int ident) {
	std::call_once(hxc_threads_atexit_once, []() { atexit(hxc_threads_atexit); });
	hxc_thread_ident = ident;
	hxc_threads_alive++;
}
static void hxc_thread_ended() {
	hxc_threads_alive--;
}
static void hxc_tick_loop() {
	for (;;) {
		std::this_thread::sleep_for(std::chrono::milliseconds(50));
		hxc_preempt_pending.store(1);
	}
}
static int hxc_thread_created() {
	int ident = hxc_next_ident++;
#ifndef __EMSCRIPTEN__
	bool expected = false;
	if (hxc_tick_running.compare_exchange_strong(expected, true)) std::thread(hxc_tick_loop).detach();
#endif
	return ident;
}
// A yield: between LeaveCriticalSection and EnterCriticalSection, a Sleep(0).
static void hxc_sleep_zero() {
#ifdef _WIN32
	Sleep(0);
#else
	sched_yield();
#endif
}
// Exit only the main thread, without running at_exit handlers. The process remains alive while
// other threads run. On Windows, libuv console initialization starts two persistent threads for
// CONOUT$; without them, the last thread ends the process with code 0.
static void hxc_main_thread_exit() {
	hx::EnterGCFreeZone();
#ifdef _WIN32
	HANDLE con = CreateFileW(L"CONOUT$", GENERIC_READ | GENERIC_WRITE, FILE_SHARE_WRITE, 0, OPEN_EXISTING, 0, 0);
	if (con != INVALID_HANDLE_VALUE) for (;;) Sleep(INFINITE);
#endif
	while (hxc_threads_alive.load() > 0) std::this_thread::sleep_for(std::chrono::milliseconds(1));
	_exit(0);
}
// End a C-registered thread without returning to its native caller.
static void hxc_c_thread_exit() {
	hx::UnregisterCurrentThread();
#ifdef _WIN32
	ExitThread(0);
#else
	pthread_exit(NULL);
#endif
}
// Flush stdout and buffered stderr before reporting the uncaught thread exception directly to C
// stderr.
static void hxc_thread_uncaught(const char* msg) {
	fflush(stdout);
	hxc_err_flush();
	fprintf(stderr, "Thread %d killed on uncaught exception %s\\n", hxc_thread_ident, msg);
	fflush(stderr);
}
')
#end
class HostRuntime {
	#if cs
	// The thread identities and the preemption tick on .NET, as the C++ above keeps them: identifiers
	// start at 1 with the main thread 0, serials at 1, and a background thread asks for a preemption every
	// 50 ms once a thread has been created.
	@:meta(System.ThreadStaticAttribute) static var netIdent:Int;
	@:meta(System.ThreadStaticAttribute) static var netSerial:Int;
	static final netLock = new NetLock();
	static var netNextIdent = 1;
	static var netNextSerial = 1;
	static var netAlive = 0;
	static var netPreempt = false;
	static var netTick = false;

	static function netTickLoop():Void {
		while (true) {
			cs.system.threading.Thread.Sleep(50);
			netPreempt = true;
		}
	}
	#end

	public static function stderrWrite(b:haxe.io.Bytes, pos:Int, len:Int):Void {
		if (len <= 0) return;
		#if cpp
		untyped __cpp__("hxc_err_write((const unsigned char*){0}->b->GetBase() + {1}, {2})", b, pos, len);
		#else
		hxc.core.HostStdio.err().writeBytes(b, pos, len);
		#end
	}

	public static function stderrWriteString(s:String):Void {
		var b = haxe.io.Bytes.ofString(s);
		stderrWrite(b, 0, b.length);
	}

	public static function stderrFlush():Void {
		#if cpp
		untyped __cpp__("hxc_err_flush()");
		#else
		hxc.core.HostStdio.err().flush();
		#end
	}

	// Flush the line together with previously buffered stderr.
	public static function stderrLine(s:String):Void {
		stderrWriteString(s + "\n");
		stderrFlush();
	}

	// Assign the thread identity; the first registered thread starts the preemption tick.
	public static function threadCreated():Int {
		#if cpp
		return untyped __cpp__("hxc_thread_created()");
		#elseif cs
		var ident = 0;
		var start = false;
		cs.Lib.lock(netLock, {
			ident = netNextIdent++;
			start = !netTick;
			netTick = true;
		});
		if (start) {
			var t = new cs.system.threading.Thread(new cs.system.threading.ThreadStart(netTickLoop));
			t.IsBackground = true;
			t.Start();
		}
		return ident;
		#else
		return 0;
		#end
	}

	// Unique OS-thread serial, including foreign threads.
	public static function threadSerial():Int {
		#if cpp
		return untyped __cpp__("hxc_thread_serial_get()");
		#elseif cs
		if (netSerial == 0) cs.Lib.lock(netLock, netSerial = netNextSerial++);
		return netSerial;
		#else
		return 0;
		#end
	}

	// Interpreter thread identity; the main thread is 0.
	public static function currentIdent():Int {
		#if cpp
		return untyped __cpp__("hxc_thread_ident");
		#elseif cs
		return netIdent;
		#else
		return 0;
		#end
	}

	public static function threadStarted(ident:Int):Void {
		#if cpp
		untyped __cpp__("hxc_thread_started({0})", ident);
		#elseif cs
		netIdent = ident;
		cs.Lib.lock(netLock, netAlive++);
		#end
	}

	public static function threadEnded():Void {
		#if cpp
		untyped __cpp__("hxc_thread_ended()");
		#elseif cs
		cs.Lib.lock(netLock, netAlive--);
		#end
	}

	public static function preemptPending():Bool {
		#if cpp
		return untyped __cpp__("hxc_preempt_pending.load(std::memory_order_relaxed) != 0");
		#elseif cs
		return netPreempt;
		#else
		return false;
		#end
	}

	public static function preemptClear():Void {
		#if cpp
		untyped __cpp__("hxc_preempt_pending.store(0)");
		#elseif cs
		netPreempt = false;
		#end
	}

	public static function sleepZero():Void {
		#if cpp
		untyped __cpp__("hxc_sleep_zero()");
		#elseif cs
		cs.system.threading.Thread.Sleep(0);
		#end
	}

	public static function mainThreadExit():Void {
		#if cpp
		untyped __cpp__("hxc_main_thread_exit()");
		#elseif cs
		while (netAlive > 0) cs.system.threading.Thread.Sleep(1);
		Sys.exit(0);
		#else
		Sys.exit(0);
		#end
	}

	// Call only after releasing the runtime lock.
	public static function cThreadExit():Void {
		#if cpp
		untyped __cpp__("hxc_c_thread_exit()");
		#end
	}

	// Report an uncaught thread exception using the runtime's standard wording.
	public static function threadUncaughtException(text:String):Void {
		#if cpp
		untyped __cpp__("hxc_thread_uncaught({0}.utf8_str())", text);
		#else
		hxc.core.HostStdio.err().writeString("Thread " + currentIdent() + " killed on uncaught exception " + text + "\n");
		#end
	}

	public static function exit(code:Int):Void {
		#if cpp
		#if emscripten
		untyped __cpp__("hxc_exit_flush({0})", code);
		hxc.core.ProcessState.clearStackAndExit(code);
		#end
		untyped __cpp__("hxc_exit_now({0})", code);
		#else
		Sys.exit(code);
		#end
	}
}

/**
 * Interpreter stderr channel backed by the runtime buffer.
 */
class HostStderrOutput extends haxe.io.Output {
	public function new() {}

	override public function writeByte(c:Int):Void {
		var b = haxe.io.Bytes.alloc(1);
		b.set(0, c);
		HostRuntime.stderrWrite(b, 0, 1);
	}

	override public function writeBytes(s:haxe.io.Bytes, pos:Int, len:Int):Int {
		if (pos < 0 || len < 0 || pos + len > s.length) throw haxe.io.Error.OutsideBounds;
		HostRuntime.stderrWrite(s, pos, len);
		return len;
	}

	override public function flush():Void {
		HostRuntime.stderrFlush();
	}
}

#if cs
// What the .NET thread counters are locked on.
class NetLock {
	public function new() {}
}
#end
