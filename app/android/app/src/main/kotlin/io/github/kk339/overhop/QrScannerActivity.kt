package io.github.kk339.lanlink

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ImageFormat
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.SurfaceTexture
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.hardware.camera2.CameraAccessException
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CaptureRequest
import android.media.Image
import android.media.ImageReader
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.util.Log
import android.util.Size
import android.util.TypedValue
import android.view.Gravity
import android.view.HapticFeedbackConstants
import android.view.Surface
import android.view.TextureView
import android.view.View
import android.view.WindowInsets
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.TextView
import com.google.zxing.BarcodeFormat
import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.LuminanceSource
import com.google.zxing.MultiFormatReader
import com.google.zxing.PlanarYUVLuminanceSource
import com.google.zxing.ReaderException
import com.google.zxing.common.HybridBinarizer
import java.util.EnumMap
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Built-in fullscreen QR scanner powered purely by Android Camera2 + ZXing core.
 *
 * Zero AppCompat / CameraX / GMS / native-library dependencies.
 * Delivers the first decoded QR text via [Activity.RESULT_OK] + [EXTRA_QR_TEXT],
 * or reports camera failures via [Activity.RESULT_CANCELED] + [EXTRA_QR_ERROR].
 */
class QrScannerActivity : Activity() {
    companion object {
        const val EXTRA_QR_TEXT = "io.github.kk339.lanlink.extra.QR_TEXT"
        const val EXTRA_QR_ERROR = "io.github.kk339.lanlink.extra.QR_ERROR"
        private const val LOG_TAG = "lanlink.qr"
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val cameraLock = Any()
    private val isDecoding = AtomicBoolean(false)
    private val resultDelivered = AtomicBoolean(false)

    private lateinit var rootLayout: FrameLayout
    private lateinit var textureView: TextureView
    private lateinit var viewfinderView: QrViewfinderView
    private lateinit var topBar: FrameLayout
    private lateinit var torchButton: TextView

    private var cameraThread: HandlerThread? = null
    private var cameraHandler: Handler? = null
    private var decodeThread: HandlerThread? = null
    private var decodeHandler: Handler? = null

    private var cameraDevice: CameraDevice? = null
    private var captureSession: CameraCaptureSession? = null
    private var imageReader: ImageReader? = null
    private var previewSurface: Surface? = null
    private var previewRequestBuilder: CaptureRequest.Builder? = null

    private var previewSize: Size = Size(1280, 720)
    private var sensorOrientation: Int = 90
    private var availableAfModes: IntArray = IntArray(0)
    private var hasFlash: Boolean = false
    @Volatile
    private var torchEnabled: Boolean = false
    @Volatile
    private var isResumed: Boolean = false

    // Reusable decode buffers (accessed exclusively on decodeThread).
    private var yPlaneBuffer: ByteArray = ByteArray(0)
    private var rotatedCropBuffer: ByteArray = ByteArray(0)

    private val qrReader: MultiFormatReader = MultiFormatReader().apply {
        val hints = EnumMap<DecodeHintType, Any>(DecodeHintType::class.java)
        hints[DecodeHintType.POSSIBLE_FORMATS] = listOf(BarcodeFormat.QR_CODE)
        hints[DecodeHintType.TRY_HARDER] = true
        setHints(hints)
    }

    private val surfaceTextureListener = object : TextureView.SurfaceTextureListener {
        override fun onSurfaceTextureAvailable(surface: SurfaceTexture, width: Int, height: Int) {
            if (isResumed && !resultDelivered.get()) {
                openCamera(width, height)
            }
        }

        override fun onSurfaceTextureSizeChanged(surface: SurfaceTexture, width: Int, height: Int) {
            configureTransform(width, height)
        }

        override fun onSurfaceTextureDestroyed(surface: SurfaceTexture): Boolean {
            closeCamera()
            return true
        }

        override fun onSurfaceTextureUpdated(surface: SurfaceTexture) = Unit
    }

    private val cameraStateCallback = object : CameraDevice.StateCallback() {
        override fun onOpened(camera: CameraDevice) {
            val shouldClose = synchronized(cameraLock) {
                if (!isResumed || resultDelivered.get() || isFinishing || isDestroyed) {
                    true
                } else {
                    cameraDevice = camera
                    false
                }
            }
            if (shouldClose) {
                try {
                    camera.close()
                } catch (_: Exception) {
                    // Best-effort cleanup.
                }
                return
            }
            createPreviewSession(camera)
        }

        override fun onDisconnected(camera: CameraDevice) {
            synchronized(cameraLock) {
                if (cameraDevice === camera) {
                    cameraDevice = null
                }
            }
            try {
                camera.close()
            } catch (_: Exception) {
                // Best-effort cleanup.
            }
        }

        override fun onError(camera: CameraDevice, error: Int) {
            synchronized(cameraLock) {
                if (cameraDevice === camera) {
                    cameraDevice = null
                }
            }
            try {
                camera.close()
            } catch (_: Exception) {
                // Best-effort cleanup.
            }
            Log.i(LOG_TAG, "camera device error: $error")
            finishWithError("无法打开摄像头（错误码 $error）")
        }
    }

    private val onImageAvailableListener = ImageReader.OnImageAvailableListener { reader ->
        val image = try {
            reader.acquireLatestImage()
        } catch (_: Exception) {
            null
        } ?: return@OnImageAvailableListener

        if (resultDelivered.get() || !isDecoding.compareAndSet(false, true)) {
            image.close()
            return@OnImageAvailableListener
        }

        try {
            val text = decodeImage(image)
            if (!text.isNullOrBlank() && resultDelivered.compareAndSet(false, true)) {
                deliverQrText(text)
            }
        } catch (_: Exception) {
            // Ignore malformed frame and keep scanning.
        } finally {
            try {
                image.close()
            } catch (_: Exception) {
                // ImageReader may have been closed concurrently during teardown.
            }
            isDecoding.set(false)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            window.attributes = window.attributes.apply {
                layoutInDisplayCutoutMode =
                    WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
            }
        }
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        buildUi()
        setContentView(rootLayout)
    }

    override fun onResume() {
        super.onResume()
        isResumed = true
        if (resultDelivered.get()) {
            return
        }
        startBackgroundThreads()
        if (textureView.isAvailable) {
            openCamera(textureView.width, textureView.height)
        } else {
            textureView.surfaceTextureListener = surfaceTextureListener
        }
    }

    override fun onPause() {
        isResumed = false
        closeCamera()
        stopBackgroundThreads()
        super.onPause()
    }

    override fun onDestroy() {
        isResumed = false
        closeCamera()
        stopBackgroundThreads()
        super.onDestroy()
    }

    private fun buildUi() {
        rootLayout = FrameLayout(this).apply {
            setBackgroundColor(Color.BLACK)
            layoutParams = FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT,
            )
        }

        textureView = TextureView(this).apply {
            layoutParams = FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT,
            )
        }
        rootLayout.addView(textureView)

        viewfinderView = QrViewfinderView(this).apply {
            layoutParams = FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT,
            )
        }
        rootLayout.addView(viewfinderView)

        topBar = FrameLayout(this).apply {
            layoutParams = FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.WRAP_CONTENT,
                Gravity.TOP,
            )
            setPadding(dp(16), dp(24), dp(16), dp(12))
        }

        val closeButton = TextView(this).apply {
            text = "✕"
            setTextColor(Color.WHITE)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 18f)
            gravity = Gravity.CENTER
            contentDescription = "关闭扫码"
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(Color.argb(112, 0, 0, 0))
                setStroke(dp(1), Color.argb(64, 255, 255, 255))
            }
            layoutParams = FrameLayout.LayoutParams(
                dp(44),
                dp(44),
                Gravity.START or Gravity.CENTER_VERTICAL,
            )
            setOnClickListener {
                setResult(Activity.RESULT_CANCELED)
                finish()
            }
        }
        topBar.addView(closeButton)

        val titleView = TextView(this).apply {
            text = "扫码连接"
            setTextColor(Color.WHITE)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 17f)
            typeface = Typeface.DEFAULT_BOLD
            gravity = Gravity.CENTER
            setShadowLayer(4f, 0f, 1f, Color.argb(140, 0, 0, 0))
            layoutParams = FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.WRAP_CONTENT,
                FrameLayout.LayoutParams.WRAP_CONTENT,
                Gravity.CENTER,
            )
        }
        topBar.addView(titleView)

        torchButton = TextView(this).apply {
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            typeface = Typeface.DEFAULT_BOLD
            gravity = Gravity.CENTER
            setPadding(dp(14), 0, dp(14), 0)
            contentDescription = "手电筒"
            visibility = View.GONE
            layoutParams = FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.WRAP_CONTENT,
                dp(40),
                Gravity.END or Gravity.CENTER_VERTICAL,
            )
            setOnClickListener { toggleTorch() }
        }
        updateTorchButtonVisual()
        topBar.addView(torchButton)

        rootLayout.addView(topBar)

        rootLayout.setOnApplyWindowInsetsListener { _, insets ->
            val topInset = extractTopInset(insets)
            topBar.setPadding(
                dp(16),
                max(topInset, dp(12)) + dp(10),
                dp(16),
                dp(12),
            )
            insets
        }
    }

    private fun extractTopInset(insets: WindowInsets): Int {
        return when {
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.R -> {
                val barTop = insets.getInsets(WindowInsets.Type.statusBars()).top
                val cutoutTop = insets.displayCutout?.safeInsetTop ?: 0
                max(barTop, cutoutTop)
            }
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.P -> {
                @Suppress("DEPRECATION")
                val barTop = insets.systemWindowInsetTop
                val cutoutTop = insets.displayCutout?.safeInsetTop ?: 0
                max(barTop, cutoutTop)
            }
            else -> {
                @Suppress("DEPRECATION")
                insets.systemWindowInsetTop
            }
        }
    }

    private fun startBackgroundThreads() {
        if (cameraThread == null) {
            cameraThread = HandlerThread("OverhopQrCamera").apply { start() }
            cameraHandler = Handler(cameraThread!!.looper)
        }
        if (decodeThread == null) {
            decodeThread = HandlerThread("OverhopQrDecode").apply { start() }
            decodeHandler = Handler(decodeThread!!.looper)
        }
    }

    private fun stopBackgroundThreads() {
        decodeThread?.let { thread ->
            thread.quitSafely()
            try {
                thread.join(1000)
            } catch (_: InterruptedException) {
                Thread.currentThread().interrupt()
            }
        }
        decodeThread = null
        decodeHandler = null

        cameraThread?.let { thread ->
            thread.quitSafely()
            try {
                thread.join(1000)
            } catch (_: InterruptedException) {
                Thread.currentThread().interrupt()
            }
        }
        cameraThread = null
        cameraHandler = null
    }

    @SuppressLint("MissingPermission")
    private fun openCamera(viewWidth: Int, viewHeight: Int) {
        if (resultDelivered.get() || isFinishing || isDestroyed) {
            return
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M &&
            checkSelfPermission(Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED
        ) {
            finishWithError("缺少相机权限")
            return
        }

        val manager = getSystemService(Context.CAMERA_SERVICE) as? CameraManager
        if (manager == null) {
            finishWithError("设备不支持相机服务")
            return
        }

        try {
            val cameraId = selectCameraId(manager)
            if (cameraId == null) {
                finishWithError("未检测到可用摄像头")
                return
            }

            val characteristics = manager.getCameraCharacteristics(cameraId)
            sensorOrientation =
                characteristics.get(CameraCharacteristics.SENSOR_ORIENTATION) ?: 90
            hasFlash =
                characteristics.get(CameraCharacteristics.FLASH_INFO_AVAILABLE) == true
            availableAfModes =
                characteristics.get(CameraCharacteristics.CONTROL_AF_AVAILABLE_MODES) ?: IntArray(0)

            val map = characteristics.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)
            if (map == null) {
                finishWithError("无法读取摄像头配置")
                return
            }

            val previewChoices = map.getOutputSizes(SurfaceTexture::class.java) ?: emptyArray()
            val yuvChoices = map.getOutputSizes(ImageFormat.YUV_420_888) ?: emptyArray()
            previewSize = choosePreviewSize(previewChoices, viewWidth, viewHeight)
            val decodeSize = chooseDecodeSize(yuvChoices, previewSize)

            mainHandler.post {
                torchButton.visibility = if (hasFlash) View.VISIBLE else View.GONE
                configureTransform(viewWidth, viewHeight)
            }

            val reader = ImageReader.newInstance(
                decodeSize.width,
                decodeSize.height,
                ImageFormat.YUV_420_888,
                2,
            )
            reader.setOnImageAvailableListener(onImageAvailableListener, decodeHandler)

            synchronized(cameraLock) {
                imageReader?.close()
                imageReader = reader
            }

            manager.openCamera(cameraId, cameraStateCallback, cameraHandler)
        } catch (error: CameraAccessException) {
            Log.i(LOG_TAG, "openCamera CameraAccessException: ${error.message}")
            finishWithError("无法访问摄像头")
        } catch (error: SecurityException) {
            Log.i(LOG_TAG, "openCamera SecurityException: ${error.message}")
            finishWithError("缺少相机权限")
        } catch (error: Exception) {
            Log.i(LOG_TAG, "openCamera failed: ${error.message ?: error.javaClass.simpleName}")
            finishWithError("启动摄像头失败")
        }
    }

    private fun selectCameraId(manager: CameraManager): String? {
        val ids = manager.cameraIdList
        if (ids.isEmpty()) {
            return null
        }
        for (id in ids) {
            val characteristics = try {
                manager.getCameraCharacteristics(id)
            } catch (_: Exception) {
                continue
            }
            if (characteristics.get(CameraCharacteristics.LENS_FACING) ==
                CameraCharacteristics.LENS_FACING_BACK
            ) {
                return id
            }
        }
        return ids[0]
    }

    private fun choosePreviewSize(choices: Array<Size>, viewWidth: Int, viewHeight: Int): Size {
        if (choices.isEmpty()) {
            return Size(1280, 720)
        }
        val targetRatio =
            if (viewWidth > 0 && viewHeight > 0) {
                max(viewWidth, viewHeight).toDouble() / min(viewWidth, viewHeight).toDouble()
            } else {
                16.0 / 9.0
            }
        val preferred = choices.filter { size ->
            val longEdge = max(size.width, size.height)
            val shortEdge = min(size.width, size.height)
            longEdge in 960..1920 && shortEdge >= 540
        }
        val pool = if (preferred.isNotEmpty()) preferred else choices.toList()
        return pool.minByOrNull { size ->
            val longEdge = max(size.width, size.height)
            val shortEdge = min(size.width, size.height)
            val ratio = longEdge.toDouble() / max(1, shortEdge).toDouble()
            val ratioDiff = abs(ratio - targetRatio)
            val sizeDiff = abs(longEdge - 1280) / 1280.0
            ratioDiff * 4.0 + sizeDiff
        } ?: choices[0]
    }

    private fun chooseDecodeSize(choices: Array<Size>, preview: Size): Size {
        if (choices.isEmpty()) {
            return Size(1280, 720)
        }
        val previewRatio =
            max(preview.width, preview.height).toDouble() /
                max(1, min(preview.width, preview.height)).toDouble()
        val preferred = choices.filter { size ->
            val longEdge = max(size.width, size.height)
            val shortEdge = min(size.width, size.height)
            longEdge in 640..1280 && shortEdge >= 480
        }
        val pool = if (preferred.isNotEmpty()) preferred else choices.toList()
        return pool.minByOrNull { size ->
            val longEdge = max(size.width, size.height)
            val shortEdge = min(size.width, size.height)
            val ratio = longEdge.toDouble() / max(1, shortEdge).toDouble()
            val ratioDiff = abs(ratio - previewRatio)
            val sizeDiff = abs(longEdge - 1080) / 1080.0
            ratioDiff * 4.0 + sizeDiff
        } ?: choices[0]
    }

    private fun createPreviewSession(camera: CameraDevice) {
        try {
            val surfaceTexture = textureView.surfaceTexture ?: return
            surfaceTexture.setDefaultBufferSize(previewSize.width, previewSize.height)
            val surface = Surface(surfaceTexture)
            val readerSurface = synchronized(cameraLock) {
                previewSurface?.release()
                previewSurface = surface
                imageReader?.surface
            } ?: return

            val builder = camera.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW).apply {
                addTarget(surface)
                addTarget(readerSurface)
                applyCameraControls(this)
            }
            synchronized(cameraLock) {
                previewRequestBuilder = builder
            }

            @Suppress("DEPRECATION")
            camera.createCaptureSession(
                listOf(surface, readerSurface),
                object : CameraCaptureSession.StateCallback() {
                    override fun onConfigured(session: CameraCaptureSession) {
                        val activeBuilder = synchronized(cameraLock) {
                            if (cameraDevice !== camera || !isResumed || resultDelivered.get()) {
                                null
                            } else {
                                captureSession = session
                                previewRequestBuilder
                            }
                        }
                        if (activeBuilder == null) {
                            try {
                                session.close()
                            } catch (_: Exception) {
                                // Best-effort cleanup.
                            }
                            return
                        }
                        try {
                            session.setRepeatingRequest(activeBuilder.build(), null, cameraHandler)
                        } catch (error: Exception) {
                            Log.i(LOG_TAG, "setRepeatingRequest failed: ${error.message}")
                            finishWithError("无法启动相机预览")
                        }
                    }

                    override fun onConfigureFailed(session: CameraCaptureSession) {
                        Log.i(LOG_TAG, "capture session configure failed")
                        finishWithError("无法初始化相机预览")
                    }
                },
                cameraHandler,
            )
        } catch (error: Exception) {
            Log.i(LOG_TAG, "createPreviewSession failed: ${error.message ?: error.javaClass.simpleName}")
            finishWithError("无法启动相机预览")
        }
    }

    private fun applyCameraControls(builder: CaptureRequest.Builder) {
        val afMode = when {
            availableAfModes.contains(CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE) ->
                CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE
            availableAfModes.contains(CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_VIDEO) ->
                CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_VIDEO
            availableAfModes.contains(CaptureRequest.CONTROL_AF_MODE_AUTO) ->
                CaptureRequest.CONTROL_AF_MODE_AUTO
            else -> null
        }
        if (afMode != null) {
            builder.set(CaptureRequest.CONTROL_AF_MODE, afMode)
        }
        builder.set(CaptureRequest.CONTROL_AE_MODE, CaptureRequest.CONTROL_AE_MODE_ON)
        builder.set(
            CaptureRequest.FLASH_MODE,
            if (torchEnabled && hasFlash) {
                CaptureRequest.FLASH_MODE_TORCH
            } else {
                CaptureRequest.FLASH_MODE_OFF
            },
        )
    }

    private fun toggleTorch() {
        if (!hasFlash) {
            return
        }
        torchEnabled = !torchEnabled
        updateTorchButtonVisual()
        val handler = cameraHandler ?: return
        handler.post {
            synchronized(cameraLock) {
                val session = captureSession ?: return@post
                val builder = previewRequestBuilder ?: return@post
                try {
                    builder.set(
                        CaptureRequest.FLASH_MODE,
                        if (torchEnabled) {
                            CaptureRequest.FLASH_MODE_TORCH
                        } else {
                            CaptureRequest.FLASH_MODE_OFF
                        },
                    )
                    session.setRepeatingRequest(builder.build(), null, handler)
                } catch (error: Exception) {
                    Log.i(LOG_TAG, "toggleTorch failed: ${error.message}")
                }
            }
        }
    }

    private fun updateTorchButtonVisual() {
        torchButton.text = if (torchEnabled) "手电筒 开" else "手电筒"
        torchButton.setTextColor(if (torchEnabled) Color.rgb(17, 24, 39) else Color.WHITE)
        torchButton.background = GradientDrawable().apply {
            shape = GradientDrawable.RECTANGLE
            cornerRadius = dp(20).toFloat()
            if (torchEnabled) {
                setColor(Color.argb(242, 255, 255, 255))
            } else {
                setColor(Color.argb(112, 0, 0, 0))
                setStroke(dp(1), Color.argb(64, 255, 255, 255))
            }
        }
    }

    /**
     * Applies a center-crop [Matrix] transform to [textureView] so the camera preview
     * fills the entire screen with true 1:1 aspect ratio (never stretched or squished).
     */
    private fun configureTransform(viewWidth: Int, viewHeight: Int) {
        if (viewWidth <= 0 || viewHeight <= 0 || previewSize.width <= 0 || previewSize.height <= 0) {
            return
        }
        val rotation = currentDisplayRotation()
        val matrix = Matrix()
        val centerX = viewWidth / 2f
        val centerY = viewHeight / 2f

        if (rotation == Surface.ROTATION_90 || rotation == Surface.ROTATION_270) {
            val viewRect = RectF(0f, 0f, viewWidth.toFloat(), viewHeight.toFloat())
            val bufferRect = RectF(0f, 0f, previewSize.height.toFloat(), previewSize.width.toFloat())
            bufferRect.offset(centerX - bufferRect.centerX(), centerY - bufferRect.centerY())
            matrix.setRectToRect(viewRect, bufferRect, Matrix.ScaleToFit.FILL)
            val scale = max(
                viewWidth.toFloat() / previewSize.width.toFloat(),
                viewHeight.toFloat() / previewSize.height.toFloat(),
            )
            matrix.postScale(scale, scale, centerX, centerY)
            matrix.postRotate(90f * (rotation - 2), centerX, centerY)
        } else {
            val swapAxes = sensorOrientation == 90 || sensorOrientation == 270
            val contentWidth = (if (swapAxes) previewSize.height else previewSize.width).toFloat()
            val contentHeight = (if (swapAxes) previewSize.width else previewSize.height).toFloat()
            val scaleXRatio = viewWidth / contentWidth
            val scaleYRatio = viewHeight / contentHeight
            val targetScale = max(scaleXRatio, scaleYRatio)
            val scaleX = targetScale / scaleXRatio
            val scaleY = targetScale / scaleYRatio
            matrix.setScale(scaleX, scaleY, centerX, centerY)
            if (rotation == Surface.ROTATION_180) {
                matrix.postRotate(180f, centerX, centerY)
            }
        }

        textureView.setTransform(matrix)
    }

    private fun currentDisplayRotation(): Int {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            display?.rotation ?: Surface.ROTATION_0
        } else {
            @Suppress("DEPRECATION")
            windowManager.defaultDisplay?.rotation ?: Surface.ROTATION_0
        }
    }

    private fun closeCamera() {
        synchronized(cameraLock) {
            try {
                captureSession?.close()
            } catch (_: Exception) {
                // Best-effort cleanup.
            }
            captureSession = null

            try {
                cameraDevice?.close()
            } catch (_: Exception) {
                // Best-effort cleanup.
            }
            cameraDevice = null

            try {
                imageReader?.close()
            } catch (_: Exception) {
                // Best-effort cleanup.
            }
            imageReader = null

            try {
                previewSurface?.release()
            } catch (_: Exception) {
                // Best-effort cleanup.
            }
            previewSurface = null
            previewRequestBuilder = null
        }
    }

    /**
     * Reads the Y luminance plane cleanly (handling arbitrary [Image.Plane.getRowStride]
     * and [Image.Plane.getPixelStride], including last-row buffers without trailing padding)
     * and decodes QR codes via ZXing [MultiFormatReader].
     */
    private fun decodeImage(image: Image): String? {
        val width = image.width
        val height = image.height
        if (width <= 0 || height <= 0 || image.planes.isEmpty()) {
            return null
        }

        val yPlane = image.planes[0]
        val yData = extractYPlane(yPlane, width, height) ?: return null

        val minEdge = min(width, height)
        val cropSize = (minEdge * 0.75f).roundToInt().coerceIn(min(64, minEdge), minEdge)
        val cropLeft = (width - cropSize) / 2
        val cropTop = (height - cropSize) / 2

        // 1. Fast path: centered square crop matching the viewfinder box.
        val cropSource = PlanarYUVLuminanceSource(
            yData,
            width,
            height,
            cropLeft,
            cropTop,
            cropSize,
            cropSize,
            false,
        )
        decodeSource(cropSource)?.let { return it }

        // 2. Fallback: full frame (handles slightly off-center or very close QR codes).
        val fullSource = PlanarYUVLuminanceSource(
            yData,
            width,
            height,
            0,
            0,
            width,
            height,
            false,
        )
        decodeSource(fullSource)?.let { return it }

        // 3. Fallback: 90-degree rotated centered crop (sensor-to-portrait orientation).
        val rotated = rotateCropClockwise90(yData, width, cropLeft, cropTop, cropSize)
        val rotatedSource = PlanarYUVLuminanceSource(
            rotated,
            cropSize,
            cropSize,
            0,
            0,
            cropSize,
            cropSize,
            false,
        )
        decodeSource(rotatedSource)?.let { return it }

        // 4. Fallback: inverted luminance (light QR on dark screen).
        decodeSource(cropSource.invert())?.let { return it }

        return null
    }

    private fun extractYPlane(plane: Image.Plane, width: Int, height: Int): ByteArray? {
        val buffer = plane.buffer ?: return null
        val rowStride = plane.rowStride
        val pixelStride = plane.pixelStride
        val needed = width * height
        if (yPlaneBuffer.size != needed) {
            yPlaneBuffer = ByteArray(needed)
        }
        val dest = yPlaneBuffer
        val limit = buffer.limit()

        if (pixelStride == 1 && rowStride == width) {
            if (limit < needed) {
                return null
            }
            buffer.position(0)
            buffer.get(dest, 0, needed)
            return dest
        }

        if (pixelStride == 1) {
            for (row in 0 until height) {
                val srcOffset = row * rowStride
                if (srcOffset + width > limit) {
                    return null
                }
                buffer.position(srcOffset)
                buffer.get(dest, row * width, width)
            }
            return dest
        }

        for (row in 0 until height) {
            val srcRowOffset = row * rowStride
            val dstRowOffset = row * width
            for (col in 0 until width) {
                val idx = srcRowOffset + col * pixelStride
                if (idx >= limit) {
                    return null
                }
                dest[dstRowOffset + col] = buffer.get(idx)
            }
        }
        return dest
    }

    private fun rotateCropClockwise90(
        src: ByteArray,
        srcWidth: Int,
        cropLeft: Int,
        cropTop: Int,
        cropSize: Int,
    ): ByteArray {
        val needed = cropSize * cropSize
        if (rotatedCropBuffer.size != needed) {
            rotatedCropBuffer = ByteArray(needed)
        }
        val dst = rotatedCropBuffer
        for (y in 0 until cropSize) {
            val srcRowOffset = (cropTop + y) * srcWidth + cropLeft
            val dstCol = cropSize - 1 - y
            for (x in 0 until cropSize) {
                dst[x * cropSize + dstCol] = src[srcRowOffset + x]
            }
        }
        return dst
    }

    private fun decodeSource(source: LuminanceSource): String? {
        return try {
            val bitmap = BinaryBitmap(HybridBinarizer(source))
            qrReader.decodeWithState(bitmap).text?.takeIf { it.isNotBlank() }
        } catch (_: ReaderException) {
            null
        } finally {
            qrReader.reset()
        }
    }

    private fun deliverQrText(text: String) {
        mainHandler.post {
            val feedback =
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    HapticFeedbackConstants.CONFIRM
                } else {
                    HapticFeedbackConstants.VIRTUAL_KEY
                }
            rootLayout.performHapticFeedback(feedback)
            closeCamera()
            setResult(Activity.RESULT_OK, Intent().putExtra(EXTRA_QR_TEXT, text))
            finish()
        }
    }

    private fun finishWithError(message: String) {
        if (!resultDelivered.compareAndSet(false, true)) {
            return
        }
        mainHandler.post {
            closeCamera()
            setResult(Activity.RESULT_CANCELED, Intent().putExtra(EXTRA_QR_ERROR, message))
            finish()
        }
    }

    private fun dp(value: Int): Int =
        TypedValue.applyDimension(
            TypedValue.COMPLEX_UNIT_DIP,
            value.toFloat(),
            resources.displayMetrics,
        ).roundToInt()

    /**
     * Fullscreen dark translucent viewfinder overlay with a centered rounded-square
     * cutout (`260dp × 260dp`), crisp corner brackets, and a subtle hint label.
     */
    private class QrViewfinderView(context: Context) : View(context) {
        private val density = resources.displayMetrics.density

        private val scrimPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.argb(148, 0, 0, 0)
            style = Paint.Style.FILL
        }

        private val borderPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.argb(72, 255, 255, 255)
            style = Paint.Style.STROKE
            strokeWidth = 1f * density
        }

        private val cornerPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.WHITE
            style = Paint.Style.STROKE
            strokeWidth = 3.5f * density
            strokeCap = Paint.Cap.ROUND
            strokeJoin = Paint.Join.ROUND
        }

        private val hintPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.argb(235, 255, 255, 255)
            textSize = TypedValue.applyDimension(
                TypedValue.COMPLEX_UNIT_SP,
                14f,
                resources.displayMetrics,
            )
            textAlign = Paint.Align.CENTER
            setShadowLayer(4f, 0f, 1f, Color.argb(160, 0, 0, 0))
        }

        private val scrimPath = Path().apply {
            fillType = Path.FillType.EVEN_ODD
        }
        private val cornerPath = Path()
        private val frameRect = RectF()
        private val hintText = "将取景框对准电脑或手机上的 Overhop 二维码"

        override fun onDraw(canvas: Canvas) {
            super.onDraw(canvas)
            val w = width.toFloat()
            val h = height.toFloat()
            if (w <= 0f || h <= 0f) {
                return
            }

            val boxSize = min(260f * density, min(w, h) * 0.72f)
            val left = (w - boxSize) / 2f
            val top = (h - boxSize) / 2f
            val right = left + boxSize
            val bottom = top + boxSize
            val radius = 16f * density
            frameRect.set(left, top, right, bottom)

            // Dark translucent scrim outside the rounded-square scan box.
            scrimPath.reset()
            scrimPath.addRect(0f, 0f, w, h, Path.Direction.CW)
            scrimPath.addRoundRect(frameRect, radius, radius, Path.Direction.CW)
            canvas.drawPath(scrimPath, scrimPaint)

            // Subtle hairline border around the scan box.
            canvas.drawRoundRect(frameRect, radius, radius, borderPaint)

            // Crisp corner brackets aligned to the rounded-square corners.
            val arm = 24f * density
            val arcDiam = radius * 2f
            cornerPath.reset()

            // Top-left bracket.
            cornerPath.moveTo(left, top + radius + arm)
            cornerPath.lineTo(left, top + radius)
            cornerPath.arcTo(left, top, left + arcDiam, top + arcDiam, 180f, 90f, false)
            cornerPath.lineTo(left + radius + arm, top)

            // Top-right bracket.
            cornerPath.moveTo(right - radius - arm, top)
            cornerPath.lineTo(right - radius, top)
            cornerPath.arcTo(right - arcDiam, top, right, top + arcDiam, 270f, 90f, false)
            cornerPath.lineTo(right, top + radius + arm)

            // Bottom-right bracket.
            cornerPath.moveTo(right, bottom - radius - arm)
            cornerPath.lineTo(right, bottom - radius)
            cornerPath.arcTo(right - arcDiam, bottom - arcDiam, right, bottom, 0f, 90f, false)
            cornerPath.lineTo(right - radius - arm, bottom)

            // Bottom-left bracket.
            cornerPath.moveTo(left + radius + arm, bottom)
            cornerPath.lineTo(left + radius, bottom)
            cornerPath.arcTo(left, bottom - arcDiam, left + arcDiam, bottom, 90f, 90f, false)
            cornerPath.lineTo(left, bottom - radius - arm)

            canvas.drawPath(cornerPath, cornerPaint)

            // Subtle hint text centered below the scan box.
            val hintY = bottom + 30f * density - hintPaint.ascent()
            val maxTextWidth = w - 48f * density
            if (hintPaint.measureText(hintText) <= maxTextWidth) {
                canvas.drawText(hintText, w / 2f, hintY, hintPaint)
            } else {
                val splitAt = hintText.indexOf(" Overhop ")
                if (splitAt > 0) {
                    val line1 = hintText.substring(0, splitAt).trim()
                    val line2 = hintText.substring(splitAt).trim()
                    val lineStep = (hintPaint.descent() - hintPaint.ascent()) * 1.25f
                    canvas.drawText(line1, w / 2f, hintY, hintPaint)
                    canvas.drawText(line2, w / 2f, hintY + lineStep, hintPaint)
                } else {
                    canvas.drawText(hintText, w / 2f, hintY, hintPaint)
                }
            }
        }
    }
}
