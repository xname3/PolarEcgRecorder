import Foundation
import Testing
@testable import PolarEcgRecorder

struct ECGPlotTests {
    private func point(_ time: UInt64, _ voltage: Double? = 0) -> ECGPlotSample {
        ECGPlotSample(timestamp: time, raw: voltage, baselineRemoved: voltage)
    }

    @Test func actualTimingPreservesGapWidthAndBreaksAllInvalidSegments() {
        let samples = [point(1000), point(1008, 1000), point(2008, -500), point(2016, nil),
                       point(2024), point(2032, .nan), point(2040), point(2040), point(2048)]
        let vertices = ECGPlotGeometry.vertices(samples, start: 1000, duration: 5000, amplitude: 1000, showRaw: true)
        #expect(vertices.count == 7)
        #expect(abs(vertices[1].x - 0.0016) < 1e-10)
        #expect(abs(vertices[2].x - vertices[1].x - 0.2) < 1e-10) // one second is one fifth of the canvas
        #expect(vertices.map(\.startsSegment) == [true, false, true, true, true, true, false])
        #expect(vertices[1].y == 0)
        #expect(vertices[2].y == 0.75)
    }

    @Test func narrowPeaksArePreservedAndFixedScaleDoesNotFlattenThem() {
        let samples: [ECGPlotSample] = (0..<1300).map { index in
            let timestamp = UInt64(index * 1000 / 130)
            let voltage: Double = index == 651 ? 3000 : 0
            return point(timestamp, voltage)
        }
        let vertices = ECGPlotGeometry.vertices(samples, start: 0, duration: 10_000, amplitude: 1000, showRaw: true)
        #expect(vertices.count == 1300)
        #expect(vertices[651].y == -1) // clipped by the canvas, never flattened into a synthetic plateau
        #expect(ECGPlotRange.fitting(samples, showRaw: true) == 3500)
        #expect(ECGPlotRange.fitting([point(0, .infinity)], showRaw: true) == 1000)
    }

    @Test func playheadAdvancesAtConstantSpeedDespitePacketSizesAndStalls() {
        var window = ECGLiveWindow()
        window.append([point(1000), point(1008)], at: 10, showRaw: false)
        let initial = window.end(at: 10)!
        #expect(initial == 808)
        window.append((1...30).map { point(1008 + UInt64($0 * 8)) }, at: 10.24, showRaw: false)
        #expect(abs(window.end(at: 10.24)! - initial - 240) < 1e-8)
        // No packets: elapsed time still advances and becomes an actual blank gap.
        #expect(abs(window.end(at: 12.24)! - initial - 2240) < 1e-8)
        window.append([point(3248)], at: 12.24, showRaw: false)
        #expect(abs(window.end(at: 12.24)! - initial - 2240) < 1e-8)
        #expect(window.samples.last?.timestamp == 3248)
    }

    @Test func packetPartitionDoesNotChangeTimeOrVoltageGeometry() {
        let samples = (0..<650).map { point(10_000 + UInt64($0 * 1000 / 130), Double($0 % 100)) }
        var together = ECGLiveWindow()
        together.append(samples, at: Double(samples.last!.timestamp) / 1000, showRaw: false)
        var batched = ECGLiveWindow()
        for chunk in stride(from: 0, to: 650, by: 50) {
            let batch = Array(samples[chunk..<chunk + 50])
            batched.append(batch, at: Double(batch.last!.timestamp) / 1000, showRaw: false)
        }
        #expect(abs(together.end(at: 15)! - batched.end(at: 15)!) < 1e-8)
        #expect(together.samples.map(\.timestamp) == batched.samples.map(\.timestamp))
        let left = ECGPlotGeometry.vertices(together.samples, start: 10_000, duration: 5000, amplitude: 1000, showRaw: true)
        let right = ECGPlotGeometry.vertices(batched.samples, start: 10_000, duration: 5000, amplitude: 1000, showRaw: true)
        #expect(left.map(\.x) == right.map(\.x))
        #expect(left.map(\.y) == right.map(\.y))
    }

    @Test func liveMemoryIsBoundedAndClockResetStartsANewWindow() {
        var window = ECGLiveWindow()
        for second in 0..<120 {
            let samples = (0..<130).map { point(UInt64(10_000 + second * 1000 + $0 * 1000 / 130)) }
            window.append(samples, at: Double(second), showRaw: false)
        }
        // A 15-second plot can still scroll back an entire screen.
        #expect((3900...ECGLiveWindow.sampleLimit).contains(window.samples.count))
        window.append([point(100)], at: 121, showRaw: false)
        #expect(window.samples.count == 1)
        #expect(window.end(at: 121) == -100)
        window.append([point(100), point(108)], at: 121.008, showRaw: false)
        #expect(window.samples.map(\.timestamp) == [100, 108])
    }

    @Test func reviewingECGDoesNotMoveWithNewPacketsAndBoundsEachGesture() {
        var live = ECGLiveWindow()
        let points = (0..<4030).map { point(10_000 + UInt64($0 * 1000 / 130)) }
        live.append(points, at: 1, showRaw: false)
        var review = ECGSnapshot(samples: live.samples, marks: [23_000], end: 40_000,
                                 center: 32_500, window: .long)
        #expect(review.start == 25_000)
        let firstPan = review.pan(from: 25_000, fraction: 0.1)
        #expect(!firstPan)
        let secondPan = review.pan(from: 25_000, fraction: 0.5)
        #expect(!secondPan)
        #expect(review.start == 17_500)
        live.append([point(80_000)], at: 40, showRaw: false)
        #expect(live.samples.count == 1)
        #expect(review.samples.count == 4030)
        #expect(review.marks == [23_000])
        #expect(review.rightEdge == 32_500)
        let pastStart = review.pan(from: review.start, fraction: 3)
        #expect(!pastStart)
        #expect(review.start == 10_000)
        let towardsLive = review.pan(from: review.start, fraction: -0.5)
        #expect(!towardsLive)
        let reachedLive = review.pan(from: review.start, fraction: -0.5)
        #expect(reachedLive)
        #expect(review.rightEdge == 40_000)
    }

    @Test func zoomBoundsRespectShortHistoryAndCursorAtBothEdges() {
        var snapshot = ECGSnapshot(samples: [point(23_000), point(29_992)], marks: [],
                                   end: 30_000, center: 22_500, window: .long)
        #expect(snapshot.start == 15_000)
        snapshot.zoom(to: .short)
        #expect(snapshot.start == 23_000)
        snapshot.zoom(to: .pair, around: 26_000)
        #expect(snapshot.start == 25_000)
        snapshot.zoom(to: .detail, around: 29_992)
        #expect(snapshot.rightEdge == 30_000)
        snapshot.zoom(to: .short, around: 23_000)
        #expect(snapshot.start == 23_000)
    }

    @Test func autoScaleExpandsImmediatelyButDoesNotPumpBetweenPackets() {
        var window = ECGLiveWindow()
        window.append([point(10_000, 2600)], at: 10, showRaw: false)
        #expect(window.automaticAmplitude == 1000) // 200 ms behind the newest sample
        window.updateScale(at: 10.21, showRaw: false)
        #expect(window.automaticAmplitude == 3000)
        window.append([point(17_000, 100)], at: 17, showRaw: false)
        #expect(window.automaticAmplitude == 3000)
        window.append([point(19_000, 100)], at: 19, showRaw: false)
        #expect(window.automaticAmplitude == 1000)
        let sample = ECGPlotSample(timestamp: 19_008, raw: 5000, baselineRemoved: 10)
        window.append([sample], at: 19.008, showRaw: false)
        window.updateScale(at: 19.22, showRaw: true, reset: true)
        #expect(window.automaticAmplitude == 5500)
    }

    @Test func lastSampleAndLastEventRemainInsideTheFinalRecordingWindow() {
        let samples = [ECGSample(timestamp: 1000, microVolts: 0, isEvent: false), ECGSample(timestamp: 11_234, microVolts: 800, isEvent: true)]
        let viewport = ECGRecordingViewport(samples: samples, events: [11_234])
        let start = viewport.origin + UInt64((viewport.maximumOffset * 1000).rounded())
        let indices = ECGWindow.indices(in: samples, from: start, to: start + 10_000)
        #expect(indices.contains(1))
        #expect(11_234 < start + 10_000)
        #expect(viewport.offset(for: 11_234) == viewport.maximumOffset)
        let withLateMark = ECGRecordingViewport(samples: samples, events: [15_000])
        #expect(withLateMark.end == 15_000)
        #expect(withLateMark.maximumOffset > viewport.maximumOffset)
    }

    @Test func squareGridKeepsTheSameTimeAndVoltageScaleInBothOrientations() {
        let amplitudes = ECGPlotRange.allCases.compactMap(\.amplitude) + [3_500, 7_000, 28_500]
        for bounds in [CGSize(width: 350, height: 190), CGSize(width: 810, height: 290)] {
            for window in ECGViewingWindow.allCases {
                for amplitude in amplitudes {
                    let grid = ECGPlotGrid(window: window, amplitude: amplitude, square: true)
                    let size = grid.size(in: bounds)
                    let width = size.width * 200 / window.milliseconds
                    let height = size.height * grid.majorMicroVolts / (2 * amplitude)
                    #expect(grid.majorMicroVolts == 500)
                    #expect(abs(width - height) < 1e-8)
                    #expect(size.width <= bounds.width + 1e-8 && size.height <= bounds.height + 1e-8)
                    let adaptive = ECGPlotGrid(window: window, amplitude: amplitude, square: false)
                    #expect(adaptive.size(in: bounds) == bounds)
                    #expect(adaptive.majorMicroVolts == ECGPlotGeometry.gridStep(amplitude: amplitude))
                }
            }
        }
    }

    @Test func displayModesDoNotModifySourceAndGridUsesVoltageUnits() {
        let sample = ECGPlotSample(timestamp: 1000, raw: 250.25, baselineRemoved: -20.5)
        #expect(sample.voltage(showRaw: true) == 250.25)
        #expect(sample.voltage(showRaw: false) == -20.5)
        #expect(ECGPlotGeometry.gridStep(amplitude: 1000) == 500)
        #expect(ECGPlotGeometry.gridStep(amplitude: 5000) == 1000)
        #expect(ECGPlotGeometry.gridStep(amplitude: 20_000) == 5000)
        #expect(ECGPlotGeometry.vertices([sample], start: 0, duration: 1000, amplitude: 1000, showRaw: true).isEmpty)
    }

    @Test func smoothingIsExplicitAndNeverChangesStoredOrOriginalSignals() {
        let points = [point(0), point(8, 1200), point(16), point(24, nil), point(32, -400), point(40)]
        let raw = ECGDisplayMode.raw.preview(points)
        let baseline = ECGDisplayMode.baseline.preview(points)
        let smooth = ECGDisplayMode.smoothed.preview(points)
        #expect(raw.map(\.raw) == points.map(\.raw))
        #expect(baseline.map(\.baselineRemoved) == points.map(\.baselineRemoved))
        #expect(smooth.map(\.raw) == points.map(\.raw))
        #expect(smooth.map(\.timestamp) == points.map(\.timestamp))
        #expect(smooth[1].baselineRemoved == 600)
        #expect(smooth[2].baselineRemoved == 0)
        #expect(smooth[3].baselineRemoved == nil)
        #expect(smooth[4].baselineRemoved == -400)
        #expect(points[1].baselineRemoved == 1200)
    }

    @Test func evenOneDroppedSampleBreaksTheLineAndResetsFilters() {
        let points = [point(1000), point(1008, 900), point(1023), point(1031)]
        let smooth = ECGDisplayMode.smoothed.preview(points)
        #expect(smooth.map(\.baselineRemoved) == points.map(\.baselineRemoved))
        let vertices = ECGPlotGeometry.vertices(points, start: 1000, duration: 5000,
                                                amplitude: 1000, showRaw: false)
        #expect(vertices.map(\.startsSegment) == [true, false, true, false])
        var filter = ECGDisplayFilter()
        let output = points.map {
            filter.process(ECGSample(timestamp: $0.timestamp, microVolts: Int32($0.raw ?? 0), isEvent: false))
        }
        #expect(output[2] == 0)
    }

    @Test func zoomRemainsCenteredAndPanningIncludesTheLastMark() {
        let points = [ECGSample(timestamp: 1000, microVolts: 0, isEvent: false),
                      ECGSample(timestamp: 60_000, microVolts: 0, isEvent: false)]
        let event: UInt64 = 61_123
        for span in ECGViewingWindow.allCases {
            let viewport = ECGRecordingViewport(samples: points, events: [event], window: span)
            let centered = viewport.keepingCenter(at: 20, from: .medium)
            #expect(centered + Double(span.rawValue) / 2 == 25)
            #expect(viewport.clamped(-1) == 0)
            #expect(viewport.clamped(1_000) == viewport.maximumOffset)
            let start = viewport.origin + UInt64((viewport.offset(for: event) * 1000).rounded())
            #expect(start + UInt64(span.milliseconds) == event + 1)
        }
        #expect(ECGViewingWindow.medium.zoomed(by: 2) == .short)
        #expect(ECGViewingWindow.medium.zoomed(by: 0.6) == .long)
    }

    @Test func scaleFollowsVisibleSamplesWhenChangingTheViewingWindow() {
        var window = ECGLiveWindow()
        window.append([point(1000, 2500)], at: 1, showRaw: true)
        window.append([point(11_000, 100)], at: 11, showRaw: true)
        #expect(window.automaticAmplitude == 1000)
        window.updateScale(at: 11, showRaw: true, visible: .long, reset: true)
        #expect(window.automaticAmplitude == 3000)
        #expect(window.samples.count == 2)
    }

    @Test func partialEventsKeepTheirIntendedDurationAndOnlyDrawAvailableCoverage() {
        let points = [ECGSample(timestamp: 92_000, microVolts: 1, isEvent: false),
                      ECGSample(timestamp: 101_000, microVolts: 2, isEvent: false)]
        let clip = ECGRecordingViewport(samples: points, events: [100_000], isEventClip: true)
        #expect(clip.origin == 70_000)
        #expect(clip.duration == 45)
        #expect(clip.offset(for: 100_000) == 25)
        let continuous = ECGRecordingViewport(samples: points, events: [100_000])
        #expect(continuous.duration == 9)
        let repeated = ECGRecordingViewport(samples: points, events: [100_000, 112_000], isEventClip: true)
        #expect(repeated.duration == 57)
    }

    @Test func zeroPhaseFilterPreservesPeakPositionAndSeparatesGapsAndFlags() {
        let signal = (0..<1301).map { i in
            ECGSample(timestamp: UInt64(i * 1000 / 130), microVolts: i == 650 ? 1200 : 20, isEvent: false)
        }
        let values = RecordedECGFilter.values(signal)
        #expect(values[650] > 1100)
        #expect(values.firstIndex(of: values.max()!) == 650)
        for i in 1...150 { #expect(abs(values[650 + i] - values[650 - i]) < 0.001) }
        let separated = [ECGSample(timestamp: 12_000, microVolts: 1500, isEvent: false),
                         ECGSample(timestamp: 12_008, microVolts: 100, isEvent: false, isCorrupt: true)]
        let result = RecordedECGFilter.values(signal + separated)
        #expect(Array(result.prefix(signal.count)) == values)
        #expect(result[signal.count] == 1500)
        #expect(result.last?.isNaN == true)
    }

    @Test func comparisonKeepsTimeAndSkipsMissingSamples() {
        let data = [point(100, 1900), point(108, 5000), point(130, 300)]
        #expect(ECGPlotRange.fitting(data, showRaw: true, since: 100, until: 108) == 2000)
        #expect(ECGProbe(time: 119, samples: data, raw: true).voltage == nil)
        #expect(ECGProbe(time: 131, samples: data, raw: true).voltage == 300)
        #expect(ECGViewingWindow.short.zoomed(by: 2) == .pair)
        #expect(ECGViewingWindow.pair.zoomed(by: 2) == .detail)
        #expect(ECGPlotRange.allCases.compactMap(\.amplitude) == [1000, 1500, 2000, 2500, 3000, 5000])
    }

    @Test func firAndNoiseDetectorRequireContinuousEvidence() {
        let data: [ECGPlotSample] = (0..<390).map { i in
            let value: Double = i == 200 ? 1000 : 0
            return point(UInt64(i * 1000 / 130), value)
        }
        let smooth = ECGDisplayMode.smoothed.preview(data, gentle: true)
        #expect(abs((smooth[200].baselineRemoved ?? 0) - 585.145) < 0.01)
        #expect(smooth[200].raw == 1000)
        #expect(smooth[199].baselineRemoved == smooth[201].baselineRemoved)
        var broken = data
        broken.remove(at: 203)
        #expect(ECGDisplayMode.smoothed.preview(broken, gentle: true)[200].baselineRemoved == 1000)
        #expect(!ECGInterference.sustained(data, before: 3000))
        var noise: [ECGPlotSample] = (0..<390).map { i in
            let value: Double = i.isMultiple(of: 2) ? 200 : -200
            return point(UInt64(i * 1000 / 130), value)
        }
        #expect(ECGInterference.sustained(noise, before: 3000))
        noise.remove(at: 200)
        #expect(!ECGInterference.sustained(noise, before: 3000))
    }
}
