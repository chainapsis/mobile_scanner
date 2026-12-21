/// @docImport 'package:mobile_scanner/src/mobile_scanner.dart';
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
// ignore: unnecessary_import needed for older Flutter sdk's
import 'package:meta/meta.dart';
import 'package:mobile_scanner/src/enums/barcode_format.dart';
import 'package:mobile_scanner/src/enums/barcode_payload_mode.dart';
import 'package:mobile_scanner/src/enums/camera_facing.dart';
import 'package:mobile_scanner/src/enums/camera_lens_type.dart';
import 'package:mobile_scanner/src/enums/detection_speed.dart';
import 'package:mobile_scanner/src/enums/mobile_scanner_error_code.dart';
import 'package:mobile_scanner/src/enums/torch_state.dart';
import 'package:mobile_scanner/src/method_channel/mobile_scanner_method_channel.dart';
import 'package:mobile_scanner/src/mobile_scanner_exception.dart';
import 'package:mobile_scanner/src/mobile_scanner_platform_interface.dart';
import 'package:mobile_scanner/src/objects/barcode.dart';
import 'package:mobile_scanner/src/objects/barcode_bytes.dart';
import 'package:mobile_scanner/src/objects/barcode_capture.dart';
import 'package:mobile_scanner/src/objects/mobile_scanner_camera_info.dart';
import 'package:mobile_scanner/src/objects/mobile_scanner_state.dart';
import 'package:mobile_scanner/src/objects/start_options.dart';
import 'package:mobile_scanner/src/objects/switch_camera_option.dart';

/// The controller for the [MobileScanner] widget.
class MobileScannerController extends ValueNotifier<MobileScannerState> {
  /// Construct a new [MobileScannerController] instance.
  MobileScannerController({
    this.autoStart = true,
    this.cameraResolution,
    this.cameraId,
    this.lensType = CameraLensType.any,
    this.detectionSpeed = DetectionSpeed.normal,
    this.payloadMode = BarcodePayloadMode.standard,
    int detectionTimeoutMs = 250,
    this.facing = CameraFacing.back,
    this.formats = const <BarcodeFormat>[],
    this.returnImage = false,
    this.torchEnabled = false,
    this.invertImage = false,
    this.autoZoom = false,
    this.initialZoom,
  }) : detectionTimeoutMs =
           detectionSpeed == DetectionSpeed.normal ||
                   (payloadMode == BarcodePayloadMode.binary &&
                       detectionSpeed == DetectionSpeed.noDuplicates)
               ? detectionTimeoutMs
               : 0,
       assert(
         detectionTimeoutMs >= 0,
         'The detection timeout must be greater than or equal to 0.',
       ),
       assert(
         facing != CameraFacing.unknown,
         'CameraFacing.unknown is not a valid camera direction.',
       ),
       super(const MobileScannerState.uninitialized());

  /// The desired resolution for the camera.
  ///
  /// When this value is provided, the camera will try to match this resolution,
  /// or fallback to the closest available resolution.
  /// When this is null, Android defaults to a resolution of 640x480.
  ///
  /// Bear in mind that changing the resolution has an effect on the aspect
  /// ratio.
  ///
  /// When the camera orientation changes,
  /// the resolution will be flipped to match the new dimensions of the display.
  ///
  /// Currently only supported on Android.
  final Size? cameraResolution;

  /// Platform-specific camera identifier to select on startup.
  ///
  /// When provided, this takes precedence over [facing] and [lensType].
  final String? cameraId;

  /// Automatically start the scanner on initialization.
  final bool autoStart;

  /// Live camera payload format. Binary mode is limited to native QR scans.
  /// Image-file analysis uses the independent platform API.
  final BarcodePayloadMode payloadMode;

  /// The detection speed for the scanner.
  ///
  /// Defaults to [DetectionSpeed.normal].
  final DetectionSpeed detectionSpeed;

  /// The detection timeout, in milliseconds, for the scanner.
  ///
  /// Applies to normal scans and binary duplicate suppression.
  /// Binary duplicate suppression compares content after native throttling.
  ///
  /// By default this is set to `250` milliseconds,
  /// which prevents memory issues on older devices.
  final int detectionTimeoutMs;

  /// The facing direction for the camera.
  ///
  /// Defaults to the back-facing camera.
  final CameraFacing facing;

  /// The lens type for the camera.
  ///
  /// This allows selection between normal, wide, and zoom lenses on devices
  /// with multiple cameras.
  ///
  /// Defaults to [CameraLensType.any], which uses the first available camera
  /// for the given [facing] direction.
  ///
  /// Currently only supported on iOS and Android.
  final CameraLensType lensType;

  /// The formats that the scanner should detect.
  ///
  /// If this is empty, all supported formats are detected.
  final List<BarcodeFormat> formats;

  /// Whether the [BarcodeCapture.image] bytes should be provided.
  ///
  /// If this is false, [BarcodeCapture.image] will always be null.
  ///
  /// Defaults to false, and is only supported on iOS, MacOS and Android.
  final bool returnImage;

  /// Legacy Android inversion option, retained for API compatibility.
  ///
  /// The Android ZXing-C++ decoder always tries both normal and inverted
  /// barcodes, regardless of this value. Preview and returned image colors are
  /// unchanged. This option has no effect on other platforms.
  final bool invertImage;

  /// Whether the flashlight should be turned on when the camera is started.
  ///
  /// Defaults to false.
  final bool torchEnabled;

  /// Whether the camera should auto zoom if the detected code is to far from
  /// the camera.
  ///
  /// Only supported on Android.
  final bool autoZoom;

  /// The initial zoom scale for the camera.
  ///
  /// Defaults to no initial zoom and is only supported on iOS, MacOS and
  /// Android.
  final double? initialZoom;

  /// The internal barcode controller, that listens for detected barcodes.
  final StreamController<BarcodeCapture> _barcodesController =
      StreamController.broadcast();

  /// Get the stream of scanned barcodes.
  ///
  /// If an error occurred during the detection of a barcode,
  /// a [MobileScannerBarcodeException] error is emitted to the stream.
  Stream<BarcodeCapture> get barcodes => _barcodesController.stream;

  /// Get the stream of available camera list changes.
  Stream<List<MobileScannerCameraInfo>> get camerasStream =>
      MobileScannerPlatform.instance.camerasStream;

  StreamSubscription<BarcodeCapture?>? _barcodesSubscription;
  StreamSubscription<TorchState>? _torchStateSubscription;
  StreamSubscription<double>? _zoomScaleSubscription;
  StreamSubscription<DeviceOrientation>? _deviceOrientationSubscription;

  bool _isDisposed = false;
  // This completer keeps track of whether the MobileScanner widget,
  // that is attached to this controller,
  // called its `initState()` lifecycle method.
  final Completer<void> _isAttachedCompleter = Completer<void>();

  // Retain private copies only for consecutive binary duplicate detection.
  // A listener may erase its received bytes immediately after processing.
  final _previousBytes = <Uint8List>[];

  void _clearPreviousBytes() {
    for (final bytes in _previousBytes) {
      bytes.fillRange(0, bytes.length, 0);
    }
    _previousBytes.clear();
  }

  BarcodeCapture? _binaryCapture(BarcodeCapture capture) {
    final codes = <Barcode>[];
    final payloads = <Uint8List>[];
    for (final code in capture.barcodes) {
      if (code.format != BarcodeFormat.qrCode) continue;
      final decoded = code.rawDecodedBytes;
      if (decoded is! DecodedBarcodeBytes || decoded.bytes.isEmpty) continue;
      payloads.add(decoded.bytes);
      codes.add(
        Barcode(
          format: code.format,
          rawDecodedBytes: decoded,
          corners: code.corners,
          size: code.size,
        ),
      );
    }
    if (codes.isEmpty) return null;
    if (detectionSpeed == DetectionSpeed.noDuplicates) {
      if (payloads.length == _previousBytes.length &&
          payloads.asMap().entries.every(
            (entry) => listEquals(entry.value, _previousBytes[entry.key]),
          )) {
        return null;
      }
      _clearPreviousBytes();
      _previousBytes.addAll(payloads.map(Uint8List.fromList));
    }
    return BarcodeCapture(
      barcodes: codes,
      image: capture.image,
      size: capture.size,
    );
  }

  void _disposeListeners() {
    _clearPreviousBytes();
    unawaited(_barcodesSubscription?.cancel());
    unawaited(_torchStateSubscription?.cancel());
    unawaited(_zoomScaleSubscription?.cancel());
    unawaited(_deviceOrientationSubscription?.cancel());

    _barcodesSubscription = null;
    _torchStateSubscription = null;
    _zoomScaleSubscription = null;
    _deviceOrientationSubscription = null;
  }

  void _setupListeners() {
    _barcodesSubscription = MobileScannerPlatform.instance.barcodesStream
        .listen(
          (barcode) {
            if (_barcodesController.isClosed || barcode == null) {
              return;
            }

            final capture =
                payloadMode == BarcodePayloadMode.binary
                    ? _binaryCapture(barcode)
                    : barcode;
            if (capture != null) _barcodesController.add(capture);
          },
          onError: (Object error) {
            if (_barcodesController.isClosed) {
              return;
            }

            _barcodesController.addError(error);
          },
          // Errors are handled gracefully by forwarding them.
          cancelOnError: false,
        );

    _torchStateSubscription = MobileScannerPlatform.instance.torchStateStream
        .listen((torchState) {
          if (_isDisposed) {
            return;
          }

          value = value.copyWith(torchState: torchState);
        });

    _zoomScaleSubscription = MobileScannerPlatform.instance.zoomScaleStateStream
        .listen((zoomScale) {
          if (_isDisposed) {
            return;
          }

          value = value.copyWith(zoomScale: zoomScale);
        });

    if (MobileScannerPlatform.instance
        case final MethodChannelMobileScanner implementation
        when defaultTargetPlatform != TargetPlatform.macOS) {
      _deviceOrientationSubscription = implementation
          .deviceOrientationChangedStream
          .listen((orientation) {
            if (_isDisposed) {
              return;
            }

            value = value.copyWith(deviceOrientation: orientation);
          });
    }
  }

  void _throwIfNotInitialized() {
    // If the controller is disposed,
    // for example, it was never started, and then disposed,
    // throw the disposed error.
    if (_isDisposed) {
      throw MobileScannerException(
        errorCode: MobileScannerErrorCode.controllerDisposed,
        errorDetails: MobileScannerErrorDetails(
          message: MobileScannerErrorCode.controllerDisposed.message,
        ),
      );
    }

    if (!value.isInitialized) {
      throw MobileScannerException(
        errorCode: MobileScannerErrorCode.controllerUninitialized,
        errorDetails: MobileScannerErrorDetails(
          message: MobileScannerErrorCode.controllerUninitialized.message,
        ),
      );
    }
  }

  /// Returns false if stop is called but not necessary, otherwise true is
  /// returned.
  bool _stop() {
    // Do nothing if not initialized or already stopped.
    // On the web, the permission popup triggers a lifecycle change from resumed
    // to inactive,
    // due to the permission popup gaining focus.
    // This would 'stop' the camera while it is not ready yet.
    if (!value.isInitialized || !value.isRunning || _isDisposed) {
      return false;
    }

    _disposeListeners();

    final oldTorchState = value.torchState;

    // After the camera stopped, set the torch state to off,
    // as the torch state callback is never called when the camera is stopped.
    // If the device does not have a torch, do not report "off".
    value = value.copyWith(
      isRunning: false,
      torchState:
          oldTorchState == TorchState.unavailable
              ? TorchState.unavailable
              : TorchState.off,
    );
    return true;
  }

  /// Analyze an image file.
  ///
  /// The [path] points to a file on the device.
  /// The [formats] specify the barcode formats that should be detected in the
  /// image.
  /// If the [formats] are omitted or empty, all formats are detected.
  ///
  /// This is only supported on Android, physical iOS devices and MacOS.
  /// This is not supported on the iOS Simulator, due to restrictions on the
  /// Simulator.
  ///
  /// Returns the [BarcodeCapture] that was found in the image.
  ///
  /// If an error occurred during the analysis of the image,
  /// a [MobileScannerBarcodeException] error is thrown.
  ///
  /// If analyzing images from a file is not supported, an [UnsupportedError]
  /// is thrown.
  Future<BarcodeCapture?> analyzeImage(
    String path, {
    List<BarcodeFormat> formats = const <BarcodeFormat>[],
  }) {
    return MobileScannerPlatform.instance.analyzeImage(path, formats: formats);
  }

  /// Build a camera preview widget.
  Widget buildCameraView() {
    _throwIfNotInitialized();

    return MobileScannerPlatform.instance.buildCameraView();
  }

  /// Reset the zoom scale of the camera.
  ///
  /// Does nothing if the camera is not running.
  Future<void> resetZoomScale() async {
    _throwIfNotInitialized();

    if (!value.isRunning) {
      return;
    }

    // When the platform has updated the zoom scale,
    // it will send an update through the zoom scale state event stream.
    await MobileScannerPlatform.instance.resetZoomScale();
  }

  /// Set the zoom scale of the camera.
  ///
  /// The [zoomScale] must be between 0.0 and 1.0 (both inclusive).
  ///
  /// If the [zoomScale] is out of range,
  /// it is adjusted to fit within the allowed range.
  ///
  /// Does nothing if the camera is not running.
  Future<void> setZoomScale(double zoomScale) async {
    _throwIfNotInitialized();

    if (!value.isRunning) {
      return;
    }

    final clampedZoomScale = zoomScale.clamp(0.0, 1.0);

    // Update the zoom scale state to the new state.
    // When the platform has updated the zoom scale,
    // it will send an update through the zoom scale state event stream.
    await MobileScannerPlatform.instance.setZoomScale(clampedZoomScale);
  }

  /// Set the focus point for the camera.
  ///
  /// The [position] must be a point between `0,0` and `1,1`, both inclusive.
  ///
  /// Does nothing if the camera is not running.
  Future<void> setFocusPoint(Offset position) async {
    _throwIfNotInitialized();

    if (!value.isRunning) {
      return;
    }

    final clampedPosition = Offset(
      position.dx.clamp(0, 1),
      position.dy.clamp(0, 1),
    );

    await MobileScannerPlatform.instance.setFocusPoint(clampedPosition);
  }

  /// Start scanning for barcodes.
  ///
  /// The [cameraDirection] can be used to specify the camera direction.
  /// If this is null, this defaults to the [facing] value.
  ///
  /// The [cameraLensType] can be used to specify the camera lens type.
  /// If this is null, this defaults to the [lensType] value.
  ///
  /// Does nothing if the camera is already running.
  /// Upon calling this method, the necessary camera permission will be
  /// requested.
  ///
  /// If the permission is denied on iOS, MacOS or Web, there is no way to
  /// request it again.
  Future<void> start({
    String? cameraId,
    CameraFacing? cameraDirection,
    CameraLensType? cameraLensType,
  }) async {
    if (_isDisposed) {
      throw MobileScannerException(
        errorCode: MobileScannerErrorCode.controllerDisposed,
        errorDetails: MobileScannerErrorDetails(
          message: MobileScannerErrorCode.controllerDisposed.message,
        ),
      );
    }

    // If start was called before the MobileScanner widget
    // had a chance to call its initState method,
    // wait for it to be called, using a timeout.
    if (!_isAttachedCompleter.isCompleted) {
      // The timeout is currently an arbitrary value,
      // which should be long enough for the next frame
      // to propagate any pending changes to the widget tree.
      await _isAttachedCompleter.future
          .timeout(const Duration(milliseconds: 500))
          .catchError((Object error, StackTrace stackTrace) {
            throw MobileScannerException(
              errorCode: MobileScannerErrorCode.controllerNotAttached,
              errorDetails: MobileScannerErrorDetails(
                message: MobileScannerErrorCode.controllerNotAttached.message,
                details: stackTrace.toString(),
              ),
            );
          });

      // Abort if the controller was disposed
      // while waiting for the widget to be attached.
      if (_isDisposed) {
        throw MobileScannerException(
          errorCode: MobileScannerErrorCode.controllerDisposed,
          errorDetails: MobileScannerErrorDetails(
            message: MobileScannerErrorCode.controllerDisposed.message,
          ),
        );
      }
    }

    if (cameraDirection == CameraFacing.unknown) {
      throw const MobileScannerException(
        errorCode: MobileScannerErrorCode.genericError,
        errorDetails: MobileScannerErrorDetails(
          message: 'CameraFacing.unknown is not a valid camera direction.',
        ),
      );
    }

    // Do nothing if the camera is already running.
    if (value.isRunning) {
      return;
    }

    if (payloadMode == BarcodePayloadMode.binary && kIsWeb) {
      throw UnsupportedError('Binary QR scanning requires a native camera.');
    }

    if (value.isStarting) {
      throw MobileScannerException(
        errorCode: MobileScannerErrorCode.controllerInitializing,
        errorDetails: MobileScannerErrorDetails(
          message: MobileScannerErrorCode.controllerInitializing.message,
        ),
      );
    }

    if (!_isDisposed) {
      value = value.copyWith(isStarting: true);
    }

    final binary = payloadMode == BarcodePayloadMode.binary;
    final options = StartOptions(
      binary: binary,
      cameraDirection: cameraDirection ?? facing,
      cameraLensType: cameraLensType ?? lensType,
      cameraResolution: cameraResolution,
      // Text-based platform duplicate filters can merge distinct binary frames.
      detectionSpeed:
          binary && detectionSpeed == DetectionSpeed.noDuplicates
              ? DetectionSpeed.normal
              : detectionSpeed,
      detectionTimeoutMs: detectionTimeoutMs,
      formats: binary ? const [BarcodeFormat.qrCode] : formats,
      returnImage: returnImage,
      torchEnabled: torchEnabled,
      invertImage: invertImage,
      autoZoom: autoZoom,
      initialZoom: initialZoom,
      cameraId: cameraId ?? this.cameraId,
    );

    try {
      _setupListeners();

      final viewAttributes = await MobileScannerPlatform.instance.start(
        options,
      );

      if (!_isDisposed) {
        value = value.copyWith(
          availableCameras: viewAttributes.numberOfCameras,
          camera: viewAttributes.camera,
          cameraDirection: viewAttributes.cameraDirection,
          cameraLensType: options.cameraLensType,
          isInitialized: true,
          isStarting: false,
          isRunning: true,
          size: viewAttributes.size,
          deviceOrientation: viewAttributes.initialDeviceOrientation,
          // Provide the current torch state.
          // Updates are provided by the `torchStateStream`.
          torchState: viewAttributes.currentTorchMode,
        );
      }
    } on MobileScannerException catch (error) {
      // The initialization finished with an error.
      // To avoid stale values, reset the camera direction,
      // output size, torch state and zoom scale to the defaults.
      if (!_isDisposed) {
        value = value.copyWith(
          cameraDirection: CameraFacing.unknown,
          camera: null,
          isInitialized: true,
          isStarting: false,
          isRunning: false,
          error: error,
          size: Size.zero,
          torchState: TorchState.unavailable,
          zoomScale: 1,
        );
      }
    }
  }

  /// Stop the camera.
  ///
  /// After calling this method, the camera can be restarted using [start].
  ///
  /// Does nothing if the camera is already stopped.
  Future<void> stop() async {
    if (_stop()) {
      await MobileScannerPlatform.instance.stop();
    }
  }

  /// Pause the camera.
  ///
  /// This method stops to update camera frame and scan barcodes.
  /// After calling this method, the camera can be restarted using [start].
  ///
  /// Does nothing if the camera is already paused or stopped.
  Future<void> pause() async {
    if (_stop()) {
      await MobileScannerPlatform.instance.pause();
    }
  }

  /// Switch the camera based on the given [option].
  ///
  /// The [option] parameter determines how the camera is switched:
  /// - [ToggleDirection]: Toggles between front and back cameras (default).
  /// - [ToggleLensType]: Cycles through available lens types on the current
  ///   camera facing direction.
  /// - [SelectCamera]: Selects a specific camera direction and/or lens type.
  ///
  /// For [ToggleDirection], does nothing if the device has less than 2 cameras,
  /// or if the current camera direction is [CameraFacing.unknown]
  /// or [CameraFacing.external].
  ///
  /// For [ToggleLensType], does nothing if the device has less than 2 lens
  /// types available.
  Future<void> switchCamera([
    SwitchCameraOption option = const ToggleDirection(),
  ]) async {
    _throwIfNotInitialized();

    switch (option) {
      case ToggleDirection():
        await _toggleCameraDirection();
      case ToggleLensType():
        await _toggleLensType();
      case SelectCamera(
        :final cameraId,
        :final facingDirection,
        :final lensType,
      ):
        await _selectCamera(
          cameraId: cameraId,
          facingDirection: facingDirection,
          lensType: lensType,
        );
    }
  }

  Future<void> _toggleCameraDirection() async {
    final availableCameras = value.availableCameras;
    final cameraDirection = value.cameraDirection;

    // Do nothing if the amount of cameras is less than 2 cameras.
    // If the the current platform does not provide the amount of cameras,
    // continue anyway.
    if (availableCameras != null && availableCameras < 2) {
      return;
    }

    // If the camera direction is not known,
    // or if the camera is an external camera, do not allow switching cameras.
    if (cameraDirection == CameraFacing.unknown ||
        cameraDirection == CameraFacing.external) {
      return;
    }

    await stop();

    switch (value.cameraDirection) {
      case CameraFacing.front:
        return start(cameraDirection: CameraFacing.back);
      case CameraFacing.back:
        return start(cameraDirection: CameraFacing.front);
      case CameraFacing.external:
      case CameraFacing.unknown:
        return;
    }
  }

  Future<void> _toggleLensType() async {
    // Fetch supported lenses fresh each time to handle dynamic camera changes
    // (e.g., external cameras being attached/detached).
    final supportedLenses = await getSupportedLenses();

    // Filter out 'any' and keep only specific lens types.
    final specificLenses =
        supportedLenses.where((lens) => lens != CameraLensType.any).toList();

    // Do nothing if there are less than 2 lens types available.
    if (specificLenses.length < 2) {
      return;
    }

    // Define the lens cycle order.
    const lensCycle = [
      CameraLensType.normal,
      CameraLensType.wide,
      CameraLensType.zoom,
    ];

    // Find the current lens type from state (default to normal if unknown).
    final stateLensType = value.cameraLensType;
    final currentLens =
        stateLensType == CameraLensType.any
            ? CameraLensType.normal
            : stateLensType;

    // Find the next available lens in the cycle.
    final currentIndex = lensCycle.indexOf(currentLens);
    CameraLensType? nextLens;

    for (var i = 1; i <= lensCycle.length; i++) {
      final candidateIndex = (currentIndex + i) % lensCycle.length;
      final candidate = lensCycle[candidateIndex];
      if (specificLenses.contains(candidate)) {
        nextLens = candidate;
        break;
      }
    }

    // If no next lens found (shouldn't happen with 2+ lenses), do nothing.
    if (nextLens == null || nextLens == currentLens) {
      return;
    }

    await stop();
    return start(
      cameraDirection: value.cameraDirection,
      cameraLensType: nextLens,
    );
  }

  Future<void> _selectCamera({
    String? cameraId,
    CameraFacing? facingDirection,
    CameraLensType lensType = CameraLensType.any,
  }) async {
    if (cameraId != null) {
      if (cameraId == value.camera?.id) {
        return;
      }

      await stop();
      return start(cameraId: cameraId);
    }

    // Use current direction if not specified.
    final targetDirection = facingDirection ?? value.cameraDirection;

    // If the target direction is unknown or external, do nothing.
    if (targetDirection == CameraFacing.unknown ||
        targetDirection == CameraFacing.external) {
      return;
    }

    // Skip if the configuration is already the same to avoid unnecessary
    // camera restarts and UI flicker.
    if (targetDirection == value.cameraDirection &&
        lensType == value.cameraLensType) {
      return;
    }

    await stop();
    return start(cameraDirection: targetDirection, cameraLensType: lensType);
  }

  /// Switches the flashlight on or off.
  ///
  /// Does nothing if the device has no torch,
  /// or if the camera is not running.
  ///
  /// If the current torch state is [TorchState.auto],
  /// the torch is turned on or off depending on its actual current state.
  Future<void> toggleTorch() async {
    _throwIfNotInitialized();

    if (!value.isRunning) {
      return;
    }

    final torchState = value.torchState;

    if (torchState == TorchState.unavailable) {
      return;
    }

    // Request the torch state to be switched to the opposite state.
    // When the platform has updated the torch state,
    // it will send an update through the torch state event stream.
    await MobileScannerPlatform.instance.toggleTorch();
  }

  /// Update the scan window with the given [window] rectangle.
  ///
  /// If [window] is null, the scan window will be reset to the full camera
  /// preview.
  Future<void> updateScanWindow(Rect? window) async {
    if (_isDisposed || !value.isInitialized) {
      return;
    }

    await MobileScannerPlatform.instance.updateScanWindow(window);
  }

  /// Get the set of supported camera lens types for the current device.
  ///
  /// Returns a set of [CameraLensType] values that are available on the
  /// device. This can be used to determine which lens types can be used
  /// with the scanner.
  ///
  /// Returns an empty set if the device has no cameras. On platforms
  /// that do not support querying specific lens types, returns a set
  /// containing only [CameraLensType.any] if cameras are available.
  ///
  /// This method can be called before starting the scanner.
  ///
  /// Throws a [MobileScannerException] if the controller has been disposed.
  ///
  /// Example:
  /// ```dart
  /// final supportedLenses = await controller.getSupportedLenses();
  /// if (supportedLenses.isEmpty) {
  ///   print('No camera lenses available');
  /// } else {
  ///   print('Available lenses: $supportedLenses');
  /// }
  /// ```
  Future<Set<CameraLensType>> getSupportedLenses() async {
    if (_isDisposed) {
      throw MobileScannerException(
        errorCode: MobileScannerErrorCode.controllerDisposed,
        errorDetails: MobileScannerErrorDetails(
          message: MobileScannerErrorCode.controllerDisposed.message,
        ),
      );
    }

    return MobileScannerPlatform.instance.getSupportedLenses();
  }

  /// Get the list of available cameras.
  ///
  /// The returned [MobileScannerCameraInfo.id] can be used with [start] or
  /// [SelectCamera.cameraId] to select an exact camera.
  Future<List<MobileScannerCameraInfo>> getAvailableCameras() async {
    if (_isDisposed) {
      throw MobileScannerException(
        errorCode: MobileScannerErrorCode.controllerDisposed,
        errorDetails: MobileScannerErrorDetails(
          message: MobileScannerErrorCode.controllerDisposed.message,
        ),
      );
    }

    return MobileScannerPlatform.instance.getAvailableCameras();
  }

  /// Dispose the controller.
  ///
  /// Once the controller is disposed, it cannot be used anymore.
  @override
  Future<void> dispose() async {
    if (_isDisposed) {
      return;
    }

    _isDisposed = true;
    // Deterministically tear down the barcode listener before disposing.
    // `_stop()` normally cancels it, but it early-returns once `_isDisposed`
    // is set, so a dispose without a preceding stop() would leak it. That
    // listener's EventChannel `onCancel` clears the shared, process-wide native
    // barcode sink; if it fired *after* the next scanner's `onListen` it would
    // clobber that scanner (live preview, zero scans). Awaiting the cancel here
    // dispatches it up front, before any next scanner subscribes.
    await _barcodesSubscription?.cancel();
    _barcodesSubscription = null;
    _disposeListeners();
    unawaited(_barcodesController.close());
    super.dispose();

    await MobileScannerPlatform.instance.dispose();
  }

  /// Signal to this [MobileScannerController] that it is attached
  /// to a [MobileScanner] widget.
  ///
  /// This method is called by `_MobileScannerState.initState()`
  /// and is not intended to be used directly.
  @internal
  void attach() {
    if (_isAttachedCompleter.isCompleted) {
      return;
    }

    _isAttachedCompleter.complete();
  }
}
