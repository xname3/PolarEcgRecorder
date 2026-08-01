import Foundation
import UIKit

// MARK: - PDF Report Generator
public class PDFReportGenerator {
    static let W: CGFloat = 595     // A4
    static let H: CGFloat = 842
    static let M: CGFloat = 44      // margin
    static let CW: CGFloat = 595 - 2 * 44 // content width

    // MARK: - Public entry point
    public static func generate(group: SessionGroup, summary: SessionSummary, completion: @escaping (Result<URL, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            var ecg = ECGAnalyzer.parseECG(group.ecgURL)
            var hr  = ECGAnalyzer.parseHR (group.hrURL)
            var hrv = ECGAnalyzer.parseHRV(group.hrvURL)
            
            do {
                _ = try ECGAnalyzer.validateDataIntegrity(ecg: &ecg, hr: &hr, hrv: &hrv)
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
                return
            }
            
            if let url = buildPDF(group: group, ecg: ecg, hr: hr, hrv: hrv, summary: summary) {
                DispatchQueue.main.async { completion(.success(url)) }
            } else {
                DispatchQueue.main.async { completion(.failure(DataIntegrityError.noData)) }
            }
        }
    }

    // MARK: - PDF builder
    private static func buildPDF(
        group: SessionGroup,
        ecg: [ECGSample], hr: [HRSample], hrv: [HRVSample], summary: SessionSummary
    ) -> URL? {

        // ── Stats ────────────────────────────────────────────────────────────
        let bpms    = hr.map  { Double($0.bpm) }
        let rollingRmssds = hrv.map { $0.rmssd }.filter { $0 > 0 }
        let avgHR   = bpms.isEmpty   ? 0.0 : bpms.reduce(0,+)   / Double(bpms.count)
        let minHR   = bpms.min()  ?? 0
        let maxHR   = bpms.max()  ?? 0
        
        let allRR   = hrv.flatMap { $0.rrIntervals }
        let globalHRV = PolarManager.calculateRMSSD(allRR)
        
        let minHRV  = rollingRmssds.min() ?? 0
        let maxHRV  = rollingRmssds.max() ?? 0
        let duration: TimeInterval = {
            guard let a = hr.first?.timestamp, let b = hr.last?.timestamp else { return 0 }
            return Double(b - a) / 1000.0
        }()

        struct ReportEvent {
            let index: Int
            let typeName: String
            let timestamp: UInt64
            let color: UIColor
        }

        var combinedEvents: [ReportEvent] = []
        for idx in ecg.indices where ecg[idx].isEvent {
            combinedEvents.append(ReportEvent(index: idx, typeName: "MANUAL EVENT MARKER", timestamp: ecg[idx].timestamp, color: .systemBlue))
        }
        for anomaly in summary.anomalies {
            if let idx = ecg.firstIndex(where: { $0.timestamp >= anomaly.timestamp }) {
                let color = anomaly.type == .dropout ? UIColor.systemRed : UIColor.systemOrange
                combinedEvents.append(ReportEvent(index: idx, typeName: "ANOMALY: \(anomaly.type.rawValue.uppercased())", timestamp: anomaly.timestamp, color: color))
            }
        }
        combinedEvents.sort(by: { $0.timestamp < $1.timestamp })

        // ── PDF setup ────────────────────────────────────────────────────────

        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: W, height: H))
        let data = renderer.pdfData { ctx in
            var currentPage = 1
            func addNewPage() {
                PDFReportGenerator.drawFooter(ctx: ctx.cgContext, pageNum: currentPage)
                currentPage += 1
                ctx.beginPage()
            }

            // ── PAGE 1: Summary ──────────────────────────────────────────────
            ctx.beginPage()
            var y = M

            // Logo strip
            let cgc = ctx.cgContext
            cgc.setFillColor(UIColor.systemRed.withAlphaComponent(0.9).cgColor)
            cgc.fill(CGRect(x: 0, y: 0, width: W, height: 6))

            // Title
            attr("COMPREHENSIVE ECG & HRV REPORT",
                 font: .boldSystemFont(ofSize: 20), color: .black)
                .draw(at: CGPoint(x: M, y: y)); y += 28

            let df = DateFormatter(); df.dateStyle = .long; df.timeStyle = .medium
            attr("Recorded: \(df.string(from: group.sessionDate))   •   Duration: \(fmtDur(duration))   •   Device: Polar H10",
                 font: .systemFont(ofSize: 10), color: .darkGray)
                .draw(at: CGPoint(x: M, y: y)); y += 16
                
            let reportId = UserDefaults.standard.string(forKey: "reportIdentification") ?? ""
            if !reportId.trimmingCharacters(in: .whitespaces).isEmpty {
                attr("Patient / ID: \(reportId)",
                     font: .systemFont(ofSize: 10, weight: .medium), color: .black)
                    .draw(at: CGPoint(x: M, y: y)); y += 16
            }

            attr("Analyzed by ECG Polar H10 App  •  Local Processing  •  Single-lead ECG (130 Hz)",
                 font: .italicSystemFont(ofSize: 9), color: .gray)
                .draw(at: CGPoint(x: M, y: y)); y += 20

            hLine(ctx: cgc, x: M, y: y, w: CW); y += 16

            // Stats grid — Heart Rate
            sectionTitle("Measurement Summary", ctx: cgc, y: &y, x: M, w: CW)
            let stats: [(String, String, String)] = [
                ("Avg HR",           fmtD(avgHR, dec: 0), "BPM"),
                ("Min HR",           "\(Int(minHR))",     "BPM"),
                ("Max HR",           "\(Int(maxHR))",     "BPM"),
                ("Global RMSSD",     globalHRV > 0 ? fmtD(globalHRV) : "N/A", "ms"),
                ("Min RMSSD",        minHRV > 0 ? fmtD(minHRV) : "N/A", "ms"),
                ("Max RMSSD",        maxHRV > 0 ? fmtD(maxHRV) : "N/A", "ms"),
                ("Events Found",     "\(combinedEvents.count)", "")            ]
            y = drawStatsGrid(stats: stats, ctx: cgc, y: y, x: M, cw: CW)
            y += 10

            // Stats grid — Advanced ECG Analysis
            sectionTitle("ECG Signal Quality & Rhythm Analysis", ctx: cgc, y: &y, x: M, w: CW)
            let ecgStats: [(String, String, String)] = [
                ("Total Beats",       "\(summary.totalBeats)",              ""),
                ("Artifact / Noise",  fmtD(summary.artifactPercent) + "%", "of windows"),
                ("pNN50",             fmtD(summary.pNN50) + "%",           "HRV index"),
                ("Tachy Burden",      fmtD(summary.tachycardiaBurden) + "%", ">100 bpm"),
                ("Brady Burden",      fmtD(summary.bradycardiaBurden) + "%", "<50 bpm"),
                ("Anomalies",         "\(summary.anomalies.count)",        "detected"),
            ]
            y = drawStatsGrid(stats: ecgStats, ctx: cgc, y: y, x: M, cw: CW)
            y += 14

            if globalHRV > 0 {
                let interp = hrvInterpretation(globalHRV)
                drawInfoBox(text: "HRV Interpretation: \(interp)",
                            ctx: cgc, y: &y, x: M, w: CW, color: hrvColor(globalHRV))
                y += 12
            }
            
            if !summary.warnings.isEmpty {
                let warningText = "Data Integrity Warnings:\n" + summary.warnings.map { "• \($0)" }.joined(separator: "\n")
                drawInfoBox(text: warningText, ctx: cgc, y: &y, x: M, w: CW, color: UIColor.systemOrange.withAlphaComponent(0.2))
                y += 12
            }
            
            // Stats grid — HR Zones
            sectionTitle("Time in HR Zones", ctx: cgc, y: &y, x: M, w: CW)
            let z = summary.hrZonesTime
            let hrZonesStats: [(String, String, String)] = [
                ("Zone 1 (50-60%)",  formatDuration(z[0]), ""),
                ("Zone 2 (60-70%)",  formatDuration(z[1]), ""),
                ("Zone 3 (70-80%)",  formatDuration(z[2]), ""),
                ("Zone 4 (80-90%)",  formatDuration(z[3]), ""),
                ("Zone 5 (90-100%)", formatDuration(z[4]), ""),
                ("", "", "")
            ]
            y = drawStatsGrid(stats: hrZonesStats, ctx: cgc, y: y, x: M, cw: CW)
            y += 14

            if hr.count > 1 {
                sectionTitle("Heart Rate Trend", ctx: cgc, y: &y, x: M, w: CW)
                drawHRChart(hr: hr, ctx: cgc,
                            rect: CGRect(x: M, y: y, width: CW, height: 110))
                y += 124
            }

            if hrv.count > 1 {
                let halfW = (CW - 16) / 2
                let topY = y
                
                sectionTitle("HRV (RMSSD) Trend", ctx: cgc, y: &y, x: M, w: halfW)
                drawHRVChart(hrv: hrv, ctx: cgc,
                             rect: CGRect(x: M, y: y, width: halfW, height: 130))
                
                var py = topY
                sectionTitle("Poincaré Plot (RR Intervals)", ctx: cgc, y: &py, x: M + halfW + 16, w: halfW)
                drawPoincarePlot(hrv: hrv, ctx: cgc,
                                 rect: CGRect(x: M + halfW + 16, y: py, width: halfW, height: 130))
                
                y += 140
            }

            // ── EVENT PAGES ──────────────────────────────────────────────────
            for (evNum, event) in combinedEvents.enumerated() {
                addNewPage()
                let cgc2 = ctx.cgContext
                cgc2.setFillColor(event.color.withAlphaComponent(0.9).cgColor)
                cgc2.fill(CGRect(x: 0, y: 0, width: W, height: 6))

                var ey = M
                let eventTime = dateFromPolarTimestamp(event.timestamp)
                let df = DateFormatter()
                df.dateStyle = .medium
                df.timeStyle = .medium
                let eventTimeStr = df.string(from: eventTime)

                attr("RECORDED EVENT \(evNum + 1) / \(combinedEvents.count)   •   \(eventTimeStr)",
                     font: .boldSystemFont(ofSize: 15), color: event.color)
                    .draw(at: CGPoint(x: M, y: ey)); ey += 22
                    
                attr("Type: \(event.typeName)", font: .boldSystemFont(ofSize: 12), color: .black)
                    .draw(at: CGPoint(x: M, y: ey)); ey += 16

                attr("ECG Window: 30s before event (▼) and 30s after  •  130 Hz  •  units µV",
                     font: .systemFont(ofSize: 9), color: .darkGray)
                    .draw(at: CGPoint(x: M, y: ey)); ey += 18

                hLine(ctx: cgc2, x: M, y: ey, w: CW); ey += 12

                // Extract 30 s before and 30 s after at index level
                let before = 130 * 30
                let after  = 130 * 30
                let start  = max(0, event.index - before)
                let end    = min(ecg.count - 1, event.index + after)
                let window = Array(ecg[start...end])
                let eventPosInWindow = event.index - start   // where marker falls in window

                // Draw 10-second strips
                let stripSamples = 130 * 10   // 1 300 samples per strip
                let stripH: CGFloat = 68
                let stripGap: CGFloat = 18
                var stripStart = 0

                while stripStart < window.count {
                    let stripEnd = min(stripStart + stripSamples, window.count)
                    let strip    = Array(window[stripStart..<stripEnd])
                    let secLabel = (stripStart - eventPosInWindow) / 130  // signed seconds relative to event
                    
                    let sampleIdx = start + stripStart
                    let stripTime = dateFromPolarTimestamp(ecg[sampleIdx].timestamp)
                    let tf = DateFormatter()
                    tf.dateFormat = "HH:mm:ss"
                    let timeStr = tf.string(from: stripTime)
                    
                    let labelStr = "\(secLabel >= 0 ? "+" : "")\(secLabel)s\n\(timeStr)"
                    let hasEvent = (stripStart...stripEnd).contains(eventPosInWindow)
                    let evXFrac: CGFloat? = hasEvent
                        ? CGFloat(eventPosInWindow - stripStart) / CGFloat(strip.count)
                        : nil

                    // Time label
                    attr(labelStr, font: .monospacedSystemFont(ofSize: 6.5, weight: .regular),
                         color: .darkGray)
                        .draw(at: CGPoint(x: M, y: ey + 4))

                    let rect = CGRect(x: M + 36, y: ey, width: CW - 36, height: stripH)
                    drawECGStrip(samples: strip.map { Double($0.microVolts) },
                                 ctx: cgc2, rect: rect,
                                 eventXFraction: evXFrac)
                    ey += stripH + stripGap

                    if ey > H - M - stripH - stripGap {
                        addNewPage()
                        ey = M
                        cgc2.setFillColor(event.color.withAlphaComponent(0.9).cgColor)
                        cgc2.fill(CGRect(x: 0, y: 0, width: W, height: 6))
                    }
                    stripStart += stripSamples
                }
            }

            // If no manual events: short note page
            if combinedEvents.isEmpty {
                addNewPage()
                var ny = M
                attr("No manual events were recorded during this session.",
                     font: .systemFont(ofSize: 13), color: .darkGray)
                    .draw(at: CGPoint(x: M, y: ny)); ny += 20
                attr("The MARK EVENT button was not pressed.",
                     font: .systemFont(ofSize: 11), color: .gray)
                    .draw(at: CGPoint(x: M, y: ny))
            }

            // ── SNIPPET PAGES (AI-detected events + HR extremes) ─────────────
            if !summary.snippets.isEmpty {
                addNewPage()
                let cgcS = ctx.cgContext
                cgcS.setFillColor(UIColor.systemPurple.withAlphaComponent(0.9).cgColor)
                cgcS.fill(CGRect(x: 0, y: 0, width: W, height: 6))
                var sy = M
                attr("AI ECG ANALYSIS — EVENT SNIPPETS (\(summary.snippets.count))",
                     font: .boldSystemFont(ofSize: 16), color: .black)
                    .draw(at: CGPoint(x: M, y: sy)); sy += 22
                attr("3-second windows centered on detected events  •  130 Hz filtered signal",
                     font: .systemFont(ofSize: 9), color: .darkGray)
                    .draw(at: CGPoint(x: M, y: sy)); sy += 18
                hLine(ctx: cgcS, x: M, y: sy, w: CW); sy += 12

                let snippetH: CGFloat = 90
                let snippetGap: CGFloat = 14

                for snippet in summary.snippets {
                    // Check if we need a new page
                    if sy + snippetH + snippetGap + 20 > H - M {
                        addNewPage()
                        sy = M
                        let cgcN = ctx.cgContext
                        cgcN.setFillColor(UIColor.systemPurple.withAlphaComponent(0.9).cgColor)
                        cgcN.fill(CGRect(x: 0, y: 0, width: W, height: 6))
                    }

                    // Snippet label
                    attr(snippet.label,
                         font: .boldSystemFont(ofSize: 10), color: snippet.color)
                        .draw(at: CGPoint(x: M, y: sy)); sy += 14

                    // Draw the snippet graph with memory safety
                    autoreleasepool {
                        let rect = CGRect(x: M, y: sy, width: CW, height: snippetH)
                        drawSnippetGraph(snippet: snippet, ctx: ctx.cgContext, rect: rect)
                    }
                    sy += snippetH + snippetGap
                }
            }

            PDFReportGenerator.drawFooter(ctx: ctx.cgContext, pageNum: currentPage)
        }

        let out = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ECG_Report_\(group.sessionKey).pdf")
        do { try data.write(to: out); return out }
        catch { print("❌ PDF write: \(error)"); return nil }
    }

    // MARK: - Drawing primitives

    private static func drawECGStrip(
        samples: [Double],
        ctx: CGContext,
        rect: CGRect,
        eventXFraction: CGFloat?
    ) {
        // Background
        ctx.setFillColor(UIColor.white.cgColor); ctx.fill(rect)

        // Minor grid
        ctx.setStrokeColor(UIColor.systemRed.withAlphaComponent(0.06).cgColor)
        ctx.setLineWidth(0.3)
        let cols = 50; let rows = 20
        for i in 0...cols { let x = rect.minX + CGFloat(i)/CGFloat(cols)*rect.width
            ctx.move(to:.init(x:x,y:rect.minY)); ctx.addLine(to:.init(x:x,y:rect.maxY)) }
        for i in 0...rows { let y = rect.minY + CGFloat(i)/CGFloat(rows)*rect.height
            ctx.move(to:.init(x:rect.minX,y:y)); ctx.addLine(to:.init(x:rect.maxX,y:y)) }
        ctx.strokePath()

        // Major grid (5 columns per big square)
        ctx.setStrokeColor(UIColor.systemRed.withAlphaComponent(0.18).cgColor)
        ctx.setLineWidth(0.6)
        for i in 0...10 { let x = rect.minX + CGFloat(i)/10.0*rect.width
            ctx.move(to:.init(x:x,y:rect.minY)); ctx.addLine(to:.init(x:x,y:rect.maxY)) }
        for i in 0...4  { let y = rect.minY + CGFloat(i)/4.0*rect.height
            ctx.move(to:.init(x:rect.minX,y:y)); ctx.addLine(to:.init(x:rect.maxX,y:y)) }
        ctx.strokePath()

        // Event marker
        if let fx = eventXFraction {
            let ex = rect.minX + fx * rect.width
            ctx.setFillColor(UIColor.systemOrange.withAlphaComponent(0.08).cgColor)
            ctx.fill(CGRect(x: ex - 6, y: rect.minY, width: 12, height: rect.height))
            ctx.setStrokeColor(UIColor.systemOrange.withAlphaComponent(0.85).cgColor)
            ctx.setLineWidth(1.5); ctx.setLineDash(phase: 0, lengths: [4,3])
            ctx.move(to:.init(x:ex,y:rect.minY)); ctx.addLine(to:.init(x:ex,y:rect.maxY))
            ctx.strokePath(); ctx.setLineDash(phase: 0, lengths: [])
        }

        // Border
        ctx.setStrokeColor(UIColor(white: 0.80, alpha: 1.0).cgColor); ctx.setLineWidth(0.5); ctx.stroke(rect)

        // ECG line
        guard samples.count >= 2 else { return }
        ctx.setStrokeColor(UIColor.systemRed.cgColor)
        ctx.setLineWidth(1.1); ctx.setLineCap(.round); ctx.setLineJoin(.round)
        let path = CGMutablePath()
        let minV = -800.0, maxV = 1400.0, range = maxV - minV
        for (i, s) in samples.enumerated() {
            let x = rect.minX + CGFloat(i) / CGFloat(samples.count) * rect.width
            let y = rect.maxY - CGFloat((min(maxV, max(minV, s)) - minV) / range) * rect.height
            i == 0 ? path.move(to:.init(x:x,y:y)) : path.addLine(to:.init(x:x,y:y))
        }
        ctx.addPath(path); ctx.strokePath()
    }

    private static func drawSnippetGraph(snippet: EventSnippet, ctx: CGContext, rect: CGRect) {
        // Background
        ctx.setFillColor(UIColor.white.cgColor); ctx.fill(rect)

        // Minor grid
        ctx.setStrokeColor(UIColor.systemRed.withAlphaComponent(0.06).cgColor)
        ctx.setLineWidth(0.3)
        let cols = 75; let rows = 20
        for i in 0...cols { let x = rect.minX + CGFloat(i)/CGFloat(cols)*rect.width
            ctx.move(to:.init(x:x,y:rect.minY)); ctx.addLine(to:.init(x:x,y:rect.maxY)) }
        for i in 0...rows { let y = rect.minY + CGFloat(i)/CGFloat(rows)*rect.height
            ctx.move(to:.init(x:rect.minX,y:y)); ctx.addLine(to:.init(x:rect.maxX,y:y)) }
        ctx.strokePath()

        // Major grid
        ctx.setStrokeColor(UIColor.systemRed.withAlphaComponent(0.18).cgColor)
        ctx.setLineWidth(0.6)
        for i in 0...15 { let x = rect.minX + CGFloat(i)/15.0*rect.width
            ctx.move(to:.init(x:x,y:rect.minY)); ctx.addLine(to:.init(x:x,y:rect.maxY)) }
        for i in 0...4  { let y = rect.minY + CGFloat(i)/4.0*rect.height
            ctx.move(to:.init(x:rect.minX,y:y)); ctx.addLine(to:.init(x:rect.maxX,y:y)) }
        ctx.strokePath()

        // Center marker
        let ex = rect.minX + 0.5 * rect.width
        ctx.setFillColor(snippet.color.withAlphaComponent(0.08).cgColor)
        ctx.fill(CGRect(x: ex - 6, y: rect.minY, width: 12, height: rect.height))
        ctx.setStrokeColor(snippet.color.withAlphaComponent(0.85).cgColor)
        ctx.setLineWidth(1.5); ctx.setLineDash(phase: 0, lengths: [4,3])
        ctx.move(to:.init(x:ex,y:rect.minY)); ctx.addLine(to:.init(x:ex,y:rect.maxY))
        ctx.strokePath(); ctx.setLineDash(phase: 0, lengths: [])

        // Border
        ctx.setStrokeColor(UIColor(white: 0.80, alpha: 1.0).cgColor); ctx.setLineWidth(0.5); ctx.stroke(rect)

        // Signal line
        guard snippet.samples.count >= 2 else { return }
        ctx.setStrokeColor(UIColor.black.cgColor)
        ctx.setLineWidth(1.0); ctx.setLineCap(.round); ctx.setLineJoin(.round)
        let path = CGMutablePath()
        
        let minV = min(-500.0, (snippet.samples.min() ?? -500.0) - 100)
        let maxV = max(1000.0, (snippet.samples.max() ?? 1000.0) + 100)
        let range = max(maxV - minV, 1.0)
        
        for (i, s) in snippet.samples.enumerated() {
            let x = rect.minX + CGFloat(i) / CGFloat(snippet.samples.count) * rect.width
            let y = rect.maxY - CGFloat((s - minV) / range) * rect.height
            i == 0 ? path.move(to:.init(x:x,y:y)) : path.addLine(to:.init(x:x,y:y))
        }
        ctx.addPath(path); ctx.strokePath()
    }

    private static func drawHRChart(hr: [HRSample], ctx: CGContext, rect: CGRect) {
        ctx.setFillColor(UIColor(white: 0.95, alpha: 1.0).cgColor); ctx.fill(rect)
        let bpms = hr.map { Double($0.bpm) }
        let lo = (bpms.min() ?? 40) - 8, hi = (bpms.max() ?? 180) + 8, rng = hi - lo
        ctx.setStrokeColor(UIColor(white: 0.85, alpha: 1.0).cgColor); ctx.setLineWidth(0.3)
        for v in stride(from: 40.0, through: 200.0, by: 20.0) {
            guard v > lo && v < hi else { continue }
            let y = rect.maxY - CGFloat((v - lo) / rng) * rect.height
            ctx.move(to:.init(x:rect.minX,y:y)); ctx.addLine(to:.init(x:rect.maxX,y:y))
            attr("\(Int(v)) ", font: .systemFont(ofSize: 6.5), color: .secondaryLabel)
                .draw(at: CGPoint(x: rect.minX + 2, y: y - 7))
        }
        ctx.strokePath()
        ctx.setStrokeColor(UIColor.systemRed.cgColor); ctx.setLineWidth(1.3)
        let p = CGMutablePath()
        for (i, s) in hr.enumerated() {
            let x = rect.minX + CGFloat(i)/CGFloat(hr.count)*rect.width
            let y = rect.maxY - CGFloat((Double(s.bpm)-lo)/rng)*rect.height
            i == 0 ? p.move(to:.init(x:x,y:y)) : p.addLine(to:.init(x:x,y:y))
        }
        ctx.addPath(p); ctx.strokePath()
        ctx.setStrokeColor(UIColor(white: 0.70, alpha: 1.0).cgColor); ctx.setLineWidth(0.5); ctx.stroke(rect)
    }

    private static func drawHRVChart(hrv: [HRVSample], ctx: CGContext, rect: CGRect) {
        let valid = hrv.filter { $0.rmssd > 0 }
        guard valid.count > 1 else { return }
        let lo = (valid.map{$0.rmssd}.min() ?? 0) * 0.85
        let hi = (valid.map{$0.rmssd}.max() ?? 100) * 1.15
        let rng = hi - lo
        let fill = CGMutablePath()
        for (i, s) in valid.enumerated() {
            let x = rect.minX + CGFloat(i)/CGFloat(valid.count)*rect.width
            let y = rect.maxY - CGFloat((s.rmssd-lo)/rng)*rect.height
            if i == 0 { fill.move(to:.init(x:x,y:rect.maxY)); fill.addLine(to:.init(x:x,y:y)) }
            else      { fill.addLine(to:.init(x:x,y:y)) }
        }
        fill.addLine(to:.init(x:rect.maxX,y:rect.maxY)); fill.closeSubpath()
        ctx.setFillColor(UIColor.systemIndigo.withAlphaComponent(0.12).cgColor)
        ctx.addPath(fill); ctx.fillPath()
        ctx.setStrokeColor(UIColor.systemIndigo.cgColor); ctx.setLineWidth(1.3)
        let p = CGMutablePath()
        for (i, s) in valid.enumerated() {
            let x = rect.minX + CGFloat(i)/CGFloat(valid.count)*rect.width
            let y = rect.maxY - CGFloat((s.rmssd-lo)/rng)*rect.height
            i == 0 ? p.move(to:.init(x:x,y:y)) : p.addLine(to:.init(x:x,y:y))
        }
        ctx.addPath(p); ctx.strokePath()
        ctx.setStrokeColor(UIColor(white: 0.80, alpha: 1.0).cgColor); ctx.setLineWidth(0.5); ctx.stroke(rect)
    }

    private static func drawPoincarePlot(hrv: [HRVSample], ctx: CGContext, rect: CGRect) {
        let rrs = hrv.flatMap { $0.rrIntervals }
        guard rrs.count > 1 else { return }
        let sorted = rrs.sorted()
        let lo = CGFloat(sorted.first ?? 300) * 0.9
        let hi = CGFloat(sorted.last ?? 1200) * 1.1
        let rng = max(hi - lo, 1)
        
        ctx.setFillColor(UIColor(white: 0.95, alpha: 1.0).cgColor)
        ctx.fill(rect)
        ctx.setStrokeColor(UIColor(white: 0.80, alpha: 1.0).cgColor)
        ctx.setLineWidth(0.5)
        ctx.stroke(rect)
        
        ctx.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        ctx.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        ctx.strokePath()
        
        ctx.setFillColor(UIColor.systemRed.withAlphaComponent(0.5).cgColor)
        for i in 0..<(rrs.count - 1) {
            let rr_n = CGFloat(rrs[i])
            let rr_np1 = CGFloat(rrs[i+1])
            let x = rect.minX + ((rr_n - lo) / rng) * rect.width
            let y = rect.maxY - ((rr_np1 - lo) / rng) * rect.height
            if x >= rect.minX && x <= rect.maxX && y >= rect.minY && y <= rect.maxY {
                ctx.fillEllipse(in: CGRect(x: x - 1.5, y: y - 1.5, width: 3, height: 3))
            }
        }
        attr("RR(n)", font: .systemFont(ofSize: 7), color: .darkGray).draw(at: CGPoint(x: rect.midX - 10, y: rect.maxY + 2))
        attr("RR(n+1)", font: .systemFont(ofSize: 7), color: .darkGray).draw(at: CGPoint(x: rect.minX + 4, y: rect.minY + 4))
    }

    private static func drawStatsGrid(
        stats: [(String, String, String)],
        ctx: CGContext, y: CGFloat, x: CGFloat, cw: CGFloat
    ) -> CGFloat {
        let cols = 3; let cellW = cw / CGFloat(cols); let cellH: CGFloat = 56
        for (i, item) in stats.enumerated() {
            let col = CGFloat(i % cols); let row = CGFloat(i / cols)
            let cx = x + col * cellW; let cy = y + row * cellH
            ctx.setFillColor(UIColor(white: 0.95, alpha: 1.0).cgColor)
            ctx.fill(CGRect(x: cx + 3, y: cy + 2, width: cellW - 6, height: cellH - 4))
            attr(item.0, font: .systemFont(ofSize: 8.5), color: .darkGray)
                .draw(at: CGPoint(x: cx + 8, y: cy + 6))
            attr(item.1, font: .boldSystemFont(ofSize: 18), color: .black)
                .draw(at: CGPoint(x: cx + 8, y: cy + 18))
            attr(item.2, font: .systemFont(ofSize: 9), color: .darkGray)
                .draw(at: CGPoint(x: cx + 8, y: cy + 40))
        }
        let rows = CGFloat((stats.count + cols - 1) / cols)
        return y + rows * cellH
    }

    private static func drawInfoBox(text: String, ctx: CGContext,
                                    y: inout CGFloat, x: CGFloat, w: CGFloat, color: UIColor) {
        let boxH: CGFloat = 30
        ctx.setFillColor(color.withAlphaComponent(0.1).cgColor)
        ctx.fill(CGRect(x: x, y: y, width: w, height: boxH))
        ctx.setStrokeColor(color.withAlphaComponent(0.4).cgColor)
        ctx.setLineWidth(0.8); ctx.stroke(CGRect(x: x, y: y, width: w, height: boxH))
        attr(text, font: .systemFont(ofSize: 10.5, weight: .medium), color: color)
            .draw(at: CGPoint(x: x + 10, y: y + 8))
        y += boxH
    }

    private static func drawFooter(ctx: CGContext, pageNum: Int) {
        let footerText = "Page \(pageNum)  •  ECG Polar H10 Report (Single-lead ECG, informational/fitness purposes only. Not a medical device.)"
        let font = UIFont.systemFont(ofSize: 7)
        let color = UIColor.lightGray
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let size = footerText.size(withAttributes: attrs)
        
        ctx.saveGState()
        let rect = CGRect(
            x: (W - size.width) / 2.0,
            y: H - 25,
            width: size.width,
            height: size.height
        )
        footerText.draw(in: rect, withAttributes: attrs)
        ctx.restoreGState()
    }

    // MARK: - Formatting helpers
    private static func sectionTitle(_ s: String, ctx: CGContext, y: inout CGFloat, x: CGFloat, w: CGFloat) {
        attr(s.uppercased(), font: .systemFont(ofSize: 10, weight: .semibold), color: .darkGray)
            .draw(at: CGPoint(x: x, y: y))
        y += 14
        ctx.setStrokeColor(UIColor(white: 0.85, alpha: 1.0).cgColor); ctx.setLineWidth(0.5)
        ctx.move(to:.init(x:x,y:y)); ctx.addLine(to:.init(x:x+w,y:y)); ctx.strokePath()
        y += 8
    }

    private static func hLine(ctx: CGContext, x: CGFloat, y: CGFloat, w: CGFloat) {
        ctx.setStrokeColor(UIColor(white: 0.80, alpha: 1.0).cgColor); ctx.setLineWidth(0.8)
        ctx.move(to:.init(x:x,y:y)); ctx.addLine(to:.init(x:x+w,y:y)); ctx.strokePath()
    }

    private static func attr(_ s: String, font: UIFont, color: UIColor) -> NSAttributedString {
        NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color])
    }

    private static func fmtD(_ v: Double, dec: Int = 1) -> String {
        String(format: "%.\(dec)f", v)
    }

    private static func fmtDur(_ t: TimeInterval) -> String {
        String(format: "%02d:%02d:%02d", Int(t)/3600, (Int(t)%3600)/60, Int(t)%60)
    }

    private static func dateFromPolarTimestamp(_ ts: UInt64) -> Date {
        let seconds = Double(ts) / 1000.0
        return Date(timeIntervalSince1970: seconds)
    }

    private static func hrvInterpretation(_ rmssd: Double) -> String {
        switch rmssd {
        case ..<20:  return "Low HRV (< 20 ms) — increased ANS load, fatigue, or pathology"
        case ..<50:  return "Normal HRV (20–50 ms) — typical adult range"
        default:     return "High HRV (> 50 ms) — good variability, healthy ANS"
        }
    }

    private static func hrvColor(_ rmssd: Double) -> UIColor {
        rmssd < 20 ? .systemRed : rmssd < 50 ? .systemOrange : .systemGreen
    }
    
    private static func formatDuration(_ duration: TimeInterval) -> String {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute, .second]
        formatter.unitsStyle = .abbreviated
        return formatter.string(from: duration) ?? "0s"
    }
}
