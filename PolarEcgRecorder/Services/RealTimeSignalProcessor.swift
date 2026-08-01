import Foundation
import UIKit

public actor RealTimeSignalProcessor {
    // MARK: - Configuration (set before streaming starts via sync methods)
    public var powerlineFilterMode: Int = 0  // 0 = Off, 1 = 50 Hz, 2 = 60 Hz
    
    // MARK: - Detection state
    private var rtThreshold: Double = 400.0
    private var rtLastPeakTimestamp: UInt64 = 0
    private var rtNormalRRs: [Double] = []
    private var rtEcgBuffer: [(timestamp: UInt64, value: Double)] = []
    
    // Butterworth high-pass filter coefficients & state (2nd-order, 0.67 Hz cutoff)
    private let btB0: Double
    private let btB1: Double
    private let btB2: Double
    private let btA1: Double
    private let btA2: Double
    private var btW1: Double = 0.0
    private var btW2: Double = 0.0
    
    // Notch filter state (2nd-order IIR)
    private var notchB0: Double = 1.0
    private var notchB1: Double = 0.0
    private var notchB2: Double = 1.0
    private var notchA1: Double = 0.0
    private var notchA2: Double = 0.0
    private var notchW1: Double = 0.0
    private var notchW2: Double = 0.0
    private var currentNotchMode: Int = 0
    
    // Peak detector state
    private var rtSearchIdx: Int = 0
    private var rtLockoutEndIndex: Int = 0
    private var rtSamplesProcessed: Int = 0
    
    // Auto-calibration
    private var isCalibrated: Bool = false
    private var calibrationBuffer: [Double] = []
    private let calibrationSamples = 650  // ~5 seconds at 130 Hz

    public init() {
        // Precompute Butterworth high-pass coefficients (0.67 Hz @ 130 Hz)
        let sampleRate: Double = 130.0
        let cutoff: Double = 0.67
        let omega = tan(Double.pi * cutoff / sampleRate)
        let omega2 = omega * omega
        let sqrt2 = sqrt(2.0)
        let denom = 1.0 + sqrt2 * omega + omega2
        
        self.btB0 =  1.0 / denom
        self.btB1 = -2.0 / denom
        self.btB2 =  1.0 / denom
        self.btA1 =  2.0 * (omega2 - 1.0) / denom
        self.btA2 =  (1.0 - sqrt2 * omega + omega2) / denom
    }
    
    // MARK: - Notch Filter Configuration
    
    /// Configures the notch filter for powerline interference removal.
    /// mode: 0 = Off, 1 = 50 Hz, 2 = 60 Hz
    public func configureNotchFilter(mode: Int) {
        guard mode != currentNotchMode else { return }
        currentNotchMode = mode
        notchW1 = 0.0
        notchW2 = 0.0
        
        guard mode > 0 else {
            notchB0 = 1.0; notchB1 = 0.0; notchB2 = 1.0
            notchA1 = 0.0; notchA2 = 0.0
            return
        }
        
        let sampleRate = 130.0
        let f0: Double = mode == 1 ? 50.0 : 60.0
        let Q: Double = 30.0  // Narrow notch — high Q for minimal signal distortion
        
        let omega0 = 2.0 * Double.pi * f0 / sampleRate
        let alpha = sin(omega0) / (2.0 * Q)
        let cosW0 = cos(omega0)
        
        let a0 = 1.0 + alpha
        notchB0 =  1.0 / a0
        notchB1 = -2.0 * cosW0 / a0
        notchB2 =  1.0 / a0
        notchA1 = -2.0 * cosW0 / a0
        notchA2 =  (1.0 - alpha) / a0
    }
    
    // MARK: - Public API
    
    public func reset() {
        rtEcgBuffer.removeAll()
        rtNormalRRs.removeAll()
        rtLastPeakTimestamp = 0
        rtThreshold = 400.0
        btW1 = 0.0; btW2 = 0.0
        notchW1 = 0.0; notchW2 = 0.0
        rtSearchIdx = 0
        rtLockoutEndIndex = 0
        rtSamplesProcessed = 0
        isCalibrated = false
        calibrationBuffer.removeAll()
    }
    
    /// Processes an entire BLE packet's worth of samples in one actor-isolated call.
    /// Guarantees serial, in-order processing with no data races.
    public func processBatch(samples: [(timestamp: UInt64, value: Int32)]) async {
        for (timestamp, value) in samples {
            processSingleSample(timestamp: timestamp, value: value)
        }
        
        // Run peak detection on accumulated buffer
        await runPeakDetection()
        
        // Trim buffer to prevent unbounded growth
        trimBuffer()
    }
    
    // MARK: - Internal Processing
    
    private func processSingleSample(timestamp: UInt64, value: Int32) {
        var v = Double(value)
        
        // Stage 1: Notch filter (powerline removal) — applied before high-pass
        if currentNotchMode > 0 {
            v = applyNotchFilter(v)
        }
        
        // Stage 2: High-pass filter (baseline wander removal)
        let filtered = applyHighPass(v)
        
        rtEcgBuffer.append((timestamp, filtered))
        rtSamplesProcessed += 1
        
        // Calibration phase: collect samples to determine initial threshold
        if !isCalibrated {
            calibrationBuffer.append(filtered)
            if calibrationBuffer.count >= calibrationSamples {
                let maxAmplitude = calibrationBuffer.max() ?? 400.0
                rtThreshold = max(200.0, maxAmplitude * 0.6)
                isCalibrated = true
                calibrationBuffer.removeAll()
                rtSearchIdx = max(0, rtEcgBuffer.count - 65)
            }
        }
    }
    
    private func applyNotchFilter(_ sample: Double) -> Double {
        let w0 = sample - notchA1 * notchW1 - notchA2 * notchW2
        let filtered = notchB0 * w0 + notchB1 * notchW1 + notchB2 * notchW2
        notchW2 = notchW1
        notchW1 = w0
        return filtered
    }
    
    private func applyHighPass(_ sample: Double) -> Double {
        let w0 = sample - btA1 * btW1 - btA2 * btW2
        let filtered = btB0 * w0 + btB1 * btW1 + btB2 * btW2
        btW2 = btW1
        btW1 = w0
        return filtered
    }
    
    private func runPeakDetection() async {
        guard isCalibrated else { return }
        
        // Need at least 65 samples ahead of search index for windowing
        while rtSearchIdx + 64 < rtEcgBuffer.count {
            let val = rtEcgBuffer[rtSearchIdx].value
            let ts = rtEcgBuffer[rtSearchIdx].timestamp
            
            if rtSearchIdx < rtLockoutEndIndex {
                rtSearchIdx += 1
                continue
            }
            
            if val > rtThreshold {
                // Find true local maximum (bounds-checked)
                let endIdx = min(rtSearchIdx + 15, rtEcgBuffer.count - 1)
                var peakIdx = rtSearchIdx
                var peakVal = val
                for j in rtSearchIdx...endIdx {
                    if rtEcgBuffer[j].value > peakVal {
                        peakVal = rtEcgBuffer[j].value
                        peakIdx = j
                    }
                }
                
                // Ensure enough samples after peak for morphology window
                if peakIdx + 64 >= rtEcgBuffer.count {
                    break
                }
                
                let detectedPeak = rtEcgBuffer[peakIdx]
                var currentRR: Double = 0
                if rtLastPeakTimestamp > 0 && detectedPeak.timestamp > rtLastPeakTimestamp {
                    // SDK timestamps are in nanoseconds — convert to milliseconds for RR
                    currentRR = Double(detectedPeak.timestamp - rtLastPeakTimestamp) / 1_000_000.0
                }
                
                // Morphology classification window: 130 samples centered on peak
                let windowStart = peakIdx - 65
                let windowEnd = peakIdx + 64
                if windowStart >= 0 {
                    let window = rtEcgBuffer[windowStart...windowEnd].map { $0.value }
                    if let maxVal = window.max(), let minVal = window.min(), (maxVal - minVal) >= 150.0 {
                        let mean = window.reduce(0, +) / Double(window.count)
                        let variance = window.map { pow($0 - mean, 2) }.reduce(0, +) / Double(window.count)
                        let std = sqrt(variance)
                        
                        if std > 0 {
                            if currentRR > 0 {
                                rtNormalRRs.append(currentRR)
                                if rtNormalRRs.count > 4 { rtNormalRRs.removeFirst() }
                            }
                        }
                    }
                }
                
                rtLastPeakTimestamp = detectedPeak.timestamp
                rtThreshold = max(250.0, peakVal * 0.6)
                
                // Adaptive lockout based on normal RR baseline
                let lockoutMs: Double
                if rtNormalRRs.isEmpty {
                    lockoutMs = 300.0
                } else {
                    let avgRR = rtNormalRRs.reduce(0, +) / Double(rtNormalRRs.count)
                    lockoutMs = min(350.0, max(200.0, avgRR * 0.40))
                }
                let lockoutSamples = Int(lockoutMs * 130.0 / 1000.0)
                rtLockoutEndIndex = peakIdx + lockoutSamples
                rtSearchIdx = peakIdx + lockoutSamples
            } else {
                // Decay threshold if no peak detected for > 2 seconds
                let timeSinceLastPeak: UInt64 = (rtLastPeakTimestamp > 0 && ts > rtLastPeakTimestamp)
                    ? (ts - rtLastPeakTimestamp) / 1_000_000  // ns → ms
                    : 0
                if timeSinceLastPeak > 2000 {
                    rtThreshold = max(200.0, rtThreshold * 0.95)
                }
                rtSearchIdx += 1
            }
        }
    }
    
    private func trimBuffer() {
        let trimCount = rtSearchIdx - 100
        if trimCount > 0 {
            rtEcgBuffer.removeFirst(trimCount)
            rtSearchIdx -= trimCount
            rtLockoutEndIndex = max(0, rtLockoutEndIndex - trimCount)
        }
    }
}
