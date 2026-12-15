import PianoLessons
import SwiftData
import SwiftUI

/// A one-page weekly report for the kids' real piano teacher: practice
/// minutes, pieces, tricky spots, mock recitals, theory and dynamics. Made
/// on the iPad and shared as a PDF (AirDrop, Mail, Messages). Nothing is
/// uploaded by the app.
struct TeacherReportView: View {
    @Binding var path: [Route]
    @Environment(PlayerState.self) private var player
    @Query(sort: \Profile.createdAt) private var profiles: [Profile]
    @Query private var results: [LessonResult]
    @Query private var logs: [PracticeLog]
    @State private var who: UUID?
    @State private var note = ""
    @State private var pdf: URL?

    private var profile: Profile? { profiles.first { $0.profileID == who } ?? profiles.first }

    @State private var skills: [SkillAttempt] = []

    private var report: TeacherReport {
        let id = profile?.profileID
        return TeacherReport.build(name: profile?.name ?? "Me",
                                   records: results.filter { $0.profileID == id }.map(\.record),
                                   practice: logs.filter { $0.profileID == id }.map { (date: $0.date, seconds: $0.seconds) },
                                   skills: skills, now: Date())
    }

    var body: some View {
        content.task(id: profile?.profileID) { skills = SkillStore.load(profile?.profileID) }
    }

    private var content: some View {
        HStack(alignment: .top, spacing: 24) {
            VStack(alignment: .leading, spacing: 16) {
                Text("Report for the teacher").font(.display(32))
                Text("A one-page summary of this week to bring to the next lesson, or to send ahead.").foregroundStyle(.secondary)
                if profiles.count > 1 {
                    Picker("Who", selection: Binding(get: { profile?.profileID }, set: { who = $0 })) {
                        ForEach(profiles) { Text($0.name).tag(Optional($0.profileID)) }
                    }
                    .pickerStyle(.segmented)
                }
                Text("A note from home (optional)").font(.headline)
                TextField("e.g. Bar 12 of the Minuet keeps tripping her up", text: $note, axis: .vertical)
                    .lineLimit(3...5)
                    .textFieldStyle(.roundedBorder)
                if let pdf {
                    ShareLink(item: pdf, subject: Text("Piano practice: \(report.name)"), message: Text(report.text)) {
                        Label("Share the PDF", systemImage: "square.and.arrow.up").font(.title3.bold()).frame(maxWidth: .infinity)
                    }
                    .glassButton(prominent: true, tint: .indigo)
                    .controlSize(.extraLarge)
                }
                ShareLink(item: report.text + (note.isEmpty ? "" : "\n\nNote from home: \(note)")) {
                    Label("Share as text", systemImage: "text.alignleft").frame(maxWidth: .infinity)
                }
                .glassButton()
                Spacer()
            }
            .frame(width: 340)

            ScrollView {
                ReportPage(report: report, note: note)
                    .frame(width: 612)
                    .shadow(color: .black.opacity(0.15), radius: 12, y: 6)
                    .padding(.bottom, 30)
            }
            .frame(maxWidth: .infinity)
        }
        .padding(24)
        .screenBackground(.indigo)
        .navigationTitle("Teacher report")
        .onAppear { who = who ?? player.currentID; makePDF() }
        .onChange(of: who) { makePDF() }
        .onChange(of: note) { makePDF() }
    }

    private func makePDF() {
        let page = ReportPage(report: report, note: note).frame(width: 612)
        let renderer = ImageRenderer(content: page)
        let name = (profile?.name ?? "Piano").replacingOccurrences(of: " ", with: "-")
        let url = FileManager.default.temporaryDirectory.appending(path: "\(name)-practice-report.pdf")
        renderer.render { size, draw in
            var box = CGRect(origin: .zero, size: CGSize(width: 612, height: max(792, size.height)))
            guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { return }
            ctx.beginPDFPage(nil)
            ctx.translateBy(x: 0, y: box.height - size.height)
            draw(ctx)
            ctx.endPDFPage()
            ctx.closePDF()
        }
        pdf = url
    }
}

/// The printable page (US Letter width).
struct ReportPage: View {
    let report: TeacherReport
    var note = ""

    var body: some View {
        let f = Date.FormatStyle().weekday(.abbreviated).day().month(.abbreviated)
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Piano practice: \(report.name)").font(.system(size: 26, weight: .bold, design: .serif))
                    Text("\(report.from.formatted(f)) – \(report.to.formatted(f)) · working at \(report.level.name)")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                }
                Spacer()
                Text("🎹").font(.system(size: 34))
            }
            Divider()
            HStack(alignment: .bottom, spacing: 22) {
                VStack(alignment: .leading) {
                    Text("\(report.totalMinutes)").font(.system(size: 40, weight: .heavy, design: .rounded))
                    Text("minutes this week").font(.caption)
                }
                VStack(alignment: .leading) {
                    Text("\(report.daysPractised)/7").font(.system(size: 40, weight: .heavy, design: .rounded))
                    Text("days practised").font(.caption)
                }
                Spacer()
                HStack(alignment: .bottom, spacing: 6) {
                    let top = max(10, report.minutes.max() ?? 10)
                    ForEach(Array(report.minutes.enumerated()), id: \.offset) { i, m in
                        VStack(spacing: 3) {
                            RoundedRectangle(cornerRadius: 3).fill(m > 0 ? Color.indigo : Color.gray.opacity(0.25))
                                .frame(width: 22, height: max(3, CGFloat(m) / CGFloat(top) * 60))
                            Text(day(i)).font(.system(size: 9))
                        }
                    }
                }
            }
            if !report.newSkills.isEmpty { section("New ideas learned", report.newSkills) }
            if !report.pieces.isEmpty {
                section("Pieces", report.pieces.prefix(8).map { p in
                    "\(p.title): played \(p.times)×, best \(String(repeating: "★", count: p.bestStars))\(p.speed.map { ", steady at \($0)% speed" } ?? "")"
                })
            }
            if !report.patterns.isEmpty { section("Patterns I've noticed", report.patterns) }
            if !report.strengths.isEmpty { section("Going well", report.strengths) }
            if !report.troubleSpots.isEmpty { section("Tricky spots to look at", report.troubleSpots) }
            if !report.fixedSpots.isEmpty { section("Tricky spots fixed this week", report.fixedSpots) }
            if !report.mockRecitals.isEmpty { section("Mock recitals", report.mockRecitals) }
            if !report.theory.isEmpty { section("Theory workbook", report.theory) }
            if !report.dynamics.isEmpty { section("Loud and soft", report.dynamics) }
            if !note.isEmpty { section("Note from home", [note]) }
            if report.pieces.isEmpty && report.totalMinutes == 0 {
                Text("No practice recorded this week yet.").foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Text("Made by Piano Teacher, the practice app we use at home. It listens to the piano and checks notes and timing; it can't judge touch or pedalling.")
                .font(.system(size: 10)).foregroundStyle(.secondary)
        }
        .padding(40)
        .frame(minHeight: 792, alignment: .top)
        .background(.white)
        .foregroundStyle(.black)
        .environment(\.colorScheme, .light)
    }

    private func day(_ i: Int) -> String {
        let d = Calendar.current.date(byAdding: .day, value: i, to: report.from) ?? report.from
        return d.formatted(.dateTime.weekday(.narrow))
    }

    private func section(_ title: String, _ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 15, weight: .bold, design: .serif))
            ForEach(lines, id: \.self) { Text("• \($0)").font(.system(size: 13)) }
        }
    }
}
