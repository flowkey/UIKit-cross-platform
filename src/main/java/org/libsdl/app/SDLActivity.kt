package org.libsdl.app

import android.app.Activity
import java.lang.reflect.Method

import android.view.*
import android.widget.RelativeLayout
import android.util.Log
import android.graphics.*
import android.view.KeyEvent.*
import android.content.Context
import android.content.pm.ActivityInfo
import android.os.Build
import android.os.SystemClock
import android.os.Looper
import android.os.MessageQueue
import android.os.ParcelFileDescriptor
import main.java.org.libsdl.app.*

private const val TAG = "SDLActivity"

// This is called SDLActivity (and not SDLRelativeLayout etc.) because of how the JVM expects
// its corresponding JNI functions to be named. Since we don't want to have control over
// the naming of most of the JNI functions (because they're in the external SDL repo), we leave this
// as is and expose a reasonably-named subclass instead.
open class SDLActivity internal constructor (context: Context?) : RelativeLayout(context),
                                            SDLOnKeyListener,
                                            SDLOnTouchListener,
                                            SurfaceHolder.Callback,
                                            Choreographer.FrameCallback,
                                            APKExtensionInputStreamOpener {

    companion object {
        private var applicationIsRunning = false

        internal val COMMAND_CHANGE_TITLE = 1
        internal val COMMAND_SET_KEEP_SCREEN_ON = 5

        // If we want to separate mouse and touch events.
        // This is only toggled in native code when a hint is set!
        // This is the only property that remains static - we probably won't use it at all long-term
        // and it is a major overhaul to change the native C code (there are a lot of dependencies)
        @JvmStatic
        internal var mSeparateMouseAndTouch = false

        private var mainQueueFileDescriptor: ParcelFileDescriptor? = null
        @JvmStatic private external fun nativeMainQueueFileDescriptor(): Int
        @JvmStatic private external fun nativeDrainMainQueue()

        /**
         * Runs the main queue from the UI thread's looper whenever work arrives, as a CFRunLoop does on Apple platforms.
         *
         * The listener is registered from Kotlin so the drain runs under the app's class loader.
         * JNI's FindClass looks classes up in that loader.
         */
        private fun runMainQueueOnLooper() {
            if (mainQueueFileDescriptor != null) {
                return
            }

            val fileDescriptor = ParcelFileDescriptor.fromFd(nativeMainQueueFileDescriptor())
            mainQueueFileDescriptor = fileDescriptor

            Looper.getMainLooper().queue.addOnFileDescriptorEventListener(
                fileDescriptor.fileDescriptor,
                MessageQueue.OnFileDescriptorEventListener.EVENT_INPUT
            ) { _, events ->
                nativeDrainMainQueue()
                events
            }
        }
    }

    private var mSurface: SurfaceView
    private var mIsSurfaceReady = false
    override var mHasFocus = false
    override var sessionStartTime: Long = SystemClock.uptimeMillis()

    private external fun nativeProcessEventsAndRender()
    private external fun nativeInit(): Int
    private external fun nativeEnterBackground()
    private external fun nativeQuit()
    private external fun nativeResume()
    private external fun onNativeResize(x: Int, y: Int, format: Int, rate: Float)
    private external fun onNativeSurfaceChanged()
    private external fun onNativeSurfaceDestroyed()
    /** Gives UIKit's Vulkan renderer the surface to present to; called again whenever it changes. */
    private external fun onNativeSurfaceReady(surface: Surface)
    /** UIKit's renderer lets go of the surface before this returns, as Android requires. */
    private external fun onNativeSurfaceLost()
    private external fun onNativeShouldRelayout()

    // SDLOnKeyListener conformance
    external override fun onNativeKeyDown(keycode: Int)
    external override fun onNativeKeyUp(keycode: Int)

    // SDLOnTouchListener conformance
    external override fun onNativeMouse(button: Int, action: Int, x: Float, y: Float)
    external override fun onNativeTouchUIKit(touchParameters: TouchParameters)
    override var mWidth: Float = 1.0f // Keep track of the surface size to normalize touch events
    override var mHeight: Float = 1.0f // Start with non-zero values to avoid potential division by zero

    // APKExtensionStreamOpener conformance
    external override fun nativeGetHint(name: String): String?
    override var expansionFile: Any? = null
    override var expansionFileMethod: Method? = null

    // Handler for the messages
    private val commandHandler by lazy { SDLCommandHandler(this.context) }

    private var isRunning = false

    init {
        Log.v(TAG, "Device: " + android.os.Build.DEVICE)
        Log.v(TAG, "Model: " + android.os.Build.MODEL)

        // Set up the surface
        mSurface = SurfaceView(context)
        mSurface.setZOrderMediaOverlay(true) // so we can cover the video (fixes Android 8 bug)

        // Opaque, so the display hardware doesn't blend it with what's behind it.
        // The app draws everything, video included.
        mSurface.holder?.setFormat(PixelFormat.RGBX_8888)
        mSurface.isFocusable = true
        mSurface.isFocusableInTouchMode = true
        mSurface.requestFocus()

        mSurface.holder?.addCallback(this)
        mSurface.setOnTouchListener(this)

        this.addView(mSurface)
    }

    private fun getDeviceDensity(): Float = context.resources.displayMetrics.density

    @Suppress("unused") // accessed via JNI
    fun getScreenDimension(): ScreenDimension {
        return ScreenDimension(mWidth, mHeight, getDeviceDensity())
    }

    @Suppress("unused")
    fun getSafeAreaInsets(): RectF {
        val zeroRect = RectF(0f, 0f, 0f, 0f)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val typeMask =
                WindowInsets.Type.displayCutout() or WindowInsets.Type.navigationBars() or WindowInsets.Type.statusBars()

            val insets = rootWindowInsets?.getInsets(typeMask) ?: return zeroRect
            val density = getDeviceDensity()

            return RectF(
                insets.left.toFloat() / density,
                insets.top.toFloat() / density,
                insets.right.toFloat() / density,
                insets.bottom.toFloat() / density
            )
        }

        return zeroRect
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        Log.v(TAG, "onWindowFocusChanged(): " + hasFocus)

        this.mHasFocus = hasFocus

        if (hasFocus) {
            handleResume()
        }
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        // Ignore certain special keys so they're handled by Android
        return when (event.keyCode) {
            KEYCODE_VOLUME_DOWN, KEYCODE_VOLUME_UP, KEYCODE_CAMERA, KEYCODE_ZOOM_IN, KEYCODE_ZOOM_OUT ->
                false
            else ->
                super.dispatchKeyEvent(event)
        }
    }

    /**
     * This method is called by SDLCommandHandler if SDL did not handle a message itself.
     * This happens if a received message contains an unsupported command.
     * Method can be overwritten to handle Messages in a different class.
     * @param command the command of the message.
     * @param param the parameter of the message. May be null.
     * @return if the message was handled in overridden method.
     */
    @Suppress("UNUSED_PARAMETER")
    fun onUnhandledMessage(command: Int, param: Any): Boolean {
        Log.v(TAG, "onUnhandledMessage()")
        return false
    }

    /**
     * This method is called by SDL using JNI.
     * @return result of getSystemService(name) but executed on UI thread.
     */
    fun getSystemServiceFromUiThread(name: String): Any? {
        return context.getSystemService(name)
    }

    private fun postFrameCallbackIfNotRunning() {
        Log.v(TAG, "postFrameCallbackIfNotRunning()")
        if (isRunning) {
            Log.v(TAG, "-> Was already running")
            return
        }

        isRunning = true
        Choreographer.getInstance().postFrameCallback(this)
    }

    private fun doNativeInitAndPostFrameCallbackIfNotRunning() {
        Log.v(TAG, "doNativeInitAndPostFrameCallbackIfNotRunning()")
        runMainQueueOnLooper()
        nativeInit()
        applicationIsRunning = true
        postFrameCallbackIfNotRunning()
    }

    fun removeFrameCallbackAndQuit() {
        Log.v(TAG, "removeFrameCallbackAndQuit()")

        // Remove any frame callback that may exist to ensure we don't try to render after destroy
        removeFrameCallback()

        // Without a running app the quit stays queued and would end the next activity's app instead.
        if (!applicationIsRunning) return
        applicationIsRunning = false

        // This eventually stops the run loop and nulls the native SDL.window
        this.nativeQuit()

        // Handles the quit event, which lets go of the app.
        this.nativeProcessEventsAndRender()
    }

    fun removeFrameCallback() {
        Log.v(TAG, "removeFrameCallback()")
        Choreographer.getInstance().removeFrameCallback(this)
        this.isRunning = false
    }

    override fun doFrame(frameTimeNanos: Long) {
        if (isRunning && mIsSurfaceReady) {
            this.nativeProcessEventsAndRender()

            // Request the next frame only after rendering the current one.
            // This should skip next frame if the current one takes too long.
            Choreographer.getInstance().postFrameCallback(this)
        }
    }

    /** Called by SDL using JNI. */
    @Suppress("unused")
    fun setActivityTitle(title: String): Boolean {
        // Called from SDLMain() thread and can't directly affect the view
        return commandHandler.sendCommand(COMMAND_CHANGE_TITLE, title)
    }

    /** Called by SDL using JNI. */
    @Suppress("unused")
    fun sendMessage(command: Int, param: Int): Boolean {
        return commandHandler.sendCommand(command, param)
    }

    /** Called by SDL using JNI. */
    @Suppress("unused")
    val nativeSurface: Surface get() = this.mSurface.holder.surface


    // Input

    /** Called by SDL using JNI. */
    @Suppress("unused")
    fun inputGetInputDeviceIds(sources: Int): IntArray {
        return InputDevice.getDeviceIds().fold(intArrayOf(0)) { result: IntArray, id: Int ->
            val device = InputDevice.getDevice(id) ?: return result
            return if (device.sources and sources != 0) (result + device.id) else result
        }
    }

    /** Called by onResume or surfaceCreated. An actual resume should be done only when the surface is ready.
     * Note: Some Android variants may send multiple surfaceChanged events, so we don't need to resume
     * every time we get one of those events, only if it comes after surfaceDestroyed
     */
    private fun handleResume() {
        Log.v(TAG, "handleResume()")

        if (mIsSurfaceReady && mHasFocus) {
            Log.d(TAG, "handleResume, all conditions met")
            this.nativeResume()
            this.handleSurfaceResume()

            if (!isRunning) { // I suspect this won't happen very often
                Log.d(TAG, "... and we weren't running!")
                // This is what nativeResume used to do:
                doNativeInitAndPostFrameCallbackIfNotRunning()
            }
        }
    }

    private fun handleSurfaceResume() {
        Log.v(TAG, "handleSurfaceResume()")
        mSurface.isFocusable = true
        mSurface.isFocusableInTouchMode = true
        mSurface.requestFocus()
        mSurface.setOnKeyListener(this)
        mSurface.setOnTouchListener(this)
    }

    override fun surfaceCreated(holder: SurfaceHolder) {
        Log.v(TAG, "surfaceCreated()")
        mHasFocus = hasFocus()

        handleResume()
    }

    // Called when the surface is resized, e.g. orientation change or activity creation
    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {
        Log.v(TAG, "surfaceChanged()")

        var sdlFormat = 0x15151002 // SDL_PIXELFORMAT_RGB565 by default
        when (format) {
            PixelFormat.RGBA_8888 -> {
                Log.v(TAG, "pixel format RGBA_8888")
                sdlFormat = 0x16462004 // SDL_PIXELFORMAT_RGBA8888
            }
            PixelFormat.RGBX_8888 -> {
                Log.v(TAG, "pixel format RGBX_8888")
                sdlFormat = 0x16261804 // SDL_PIXELFORMAT_RGBX8888
            }
            PixelFormat.RGB_565 -> {
                Log.v(TAG, "pixel format RGB_565")
                sdlFormat = 0x15151002 // SDL_PIXELFORMAT_RGB565
            }
            PixelFormat.RGB_888 -> {
                Log.v(TAG, "pixel format RGB_888")
                // Not sure this is right, maybe SDL_PIXELFORMAT_RGB24 instead?
                sdlFormat = 0x16161804 // SDL_PIXELFORMAT_RGB888
            }
            else -> Log.w("SDL", "pixel format unknown " + format)
        }

        if (width == 0 || height == 0) {
            Log.v(TAG, "skipping due to invalid surface dimensions: $width x $height")
            return
        }

        mWidth = width.toFloat()
        mHeight = height.toFloat()

        this.onNativeResize(mWidth.toInt(), mHeight.toInt(), sdlFormat, display.refreshRate)
        Log.v(TAG, "Window size: " + mWidth + "x" + mHeight)

        // Set mIsSurfaceReady to 'true' *before* making a call to handleResume
        mIsSurfaceReady = true
        onNativeSurfaceChanged()
        onNativeSurfaceReady(holder.surface)

        doNativeInitAndPostFrameCallbackIfNotRunning()

        if (mHasFocus) {
            handleSurfaceResume()
        }
    }

    // Called when we lose the surface
    override fun surfaceDestroyed(holder: SurfaceHolder) {
        Log.v(TAG, "surfaceDestroyed()")
        mIsSurfaceReady = false
        onNativeSurfaceLost()
        onNativeSurfaceDestroyed()
        nativeEnterBackground()
        removeFrameCallback()
    }

    /** Called by SDL using JNI. */
    @Suppress("unused")
    fun removeCallbacks() {
        Log.v(TAG, "removeCallbacks()")
        mSurface.setOnTouchListener(null)
        mSurface.holder?.removeCallback(this) // should only happen on SDL_Quit
        nativeSurface.release()
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return
        setOnApplyWindowInsetsListener { v, insets ->
            this.onNativeShouldRelayout()
            insets
        }

        requestApplyInsets()
    }

    override fun onDetachedFromWindow() {
        super.onDetachedFromWindow()
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return
        setOnApplyWindowInsetsListener(null)
    }
}

data class ScreenDimension(val width: Float, val height: Float, val scale: Float)
