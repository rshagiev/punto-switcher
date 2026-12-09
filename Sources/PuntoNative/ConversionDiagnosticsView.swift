import SwiftUI
import UniformTypeIdentifiers

struct ConversionDiagnosticsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var diagnostics: ConversionDiagnostics
    let makeReport: (String) throws -> Data
    @State private var example = ""
    @State private var report: DiagnosticDocument?
    @State private var showExporter = false
    @State private var exportFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(systemName: "stethoscope")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 42, height: 42)
                    .background(.blue.gradient, in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityHidden(true)
                Text("Диагностика автокоррекции").font(.title2.bold())
            }

            Text("Включите запись и повторите проблему. В логе будут причины пропусков, раскладки и версии приложений. Из текста в файл попадёт только введённый здесь пример.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Label(diagnostics.isRecording ? "Идёт запись" : (diagnostics.hasSession ? "Запись остановлена" : "Запись выключена"),
                      systemImage: diagnostics.isRecording ? "record.circle.fill" : "circle")
                    .foregroundStyle(diagnostics.isRecording ? Color.red : .secondary)
                Spacer()
                if diagnostics.isRecording {
                    Button("Остановить") { diagnostics.stop() }
                } else {
                    Button(diagnostics.hasSession ? "Начать заново" : "Начать запись") { diagnostics.start() }
                }
            }
            .padding(12)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 6) {
                Text("Пример для GitHub").font(.headline)
                TextField("Что набрали, что получилось и что ожидали", text: $example, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(2...4)
            }

            HStack {
                Link("Открыть GitHub Issues", destination: URL(string: "https://github.com/rshagiev/punto-switcher/issues")!)
                Spacer()
                Button("Закрыть") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Экспортировать лог…", action: export)
                    .buttonStyle(.borderedProminent)
                    .disabled(!diagnostics.hasSession)
            }
        }
        .padding(26)
        .frame(width: 560)
        .fileExporter(isPresented: $showExporter, document: report, contentType: .json, defaultFilename: "Punto-diagnostics") { result in
            report = nil
            if case .failure = result { exportFailed = true }
        }
        .alert("Не удалось сохранить лог", isPresented: $exportFailed) {
            Button("OK", role: .cancel) {}
        }
    }

    private func export() {
        do {
            report = DiagnosticDocument(data: try makeReport(example))
            showExporter = true
        } catch {
            exportFailed = true
        }
    }
}

private struct DiagnosticDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
