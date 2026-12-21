import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct PayloadsView: View {
    @EnvironmentObject var app: AppModel
    @State private var editing: PayloadFile?
    @State private var importing = false

    private let columns = [GridItem(.adaptive(minimum: 100), spacing: 14)]

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                Text("Нажмите на payload — он сразу отправится в BinLoader PS4 (порт 9090, при отказе 9021). Удерживайте палец, чтобы изменить имя и иконку.")
                    .font(.caption).foregroundColor(app.theme.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)

                SectionTitle("На PS4")
                if app.payloadsLoading { ProgressView() }
                if app.remotePayloads.isEmpty && !app.payloadsLoading {
                    Text(app.connected
                         ? "Файлы .bin/.elf не найдены в /data/GoldHEN/payloads, /data/payloads и /data/etaHEN/payloads."
                         : "Подключитесь к PS4, чтобы увидеть payload'ы на консоли.")
                        .font(.footnote).foregroundColor(app.theme.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(app.remotePayloads) { tile($0) }
                }

                SectionTitle("На телефоне")
                if app.localPayloads.isEmpty {
                    Text("Нажмите «+», чтобы добавить .bin/.elf. Файлы хранятся в приложении и доступны без PS4.")
                        .font(.footnote).foregroundColor(app.theme.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(app.localPayloads) { tile($0) }
                }
            }
            .padding()
        }
        .background(app.theme.bg.ignoresSafeArea())
        .navigationTitle("Payload'ы")
        .refreshable { await app.loadPayloads() }
        .task { await app.loadPayloads() }
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button { Task { await app.loadPayloads() } } label: { Image(systemName: "arrow.clockwise") }
                Button { importing = true } label: { Image(systemName: "plus") }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { r in
            if case .success(let urls) = r { for u in urls { app.importPayload(u) } }
        }
        .sheet(item: $editing) { f in PayloadEditor(file: f) }
    }

    private func tile(_ f: PayloadFile) -> some View {
        Button {
            Task { await app.sendPayloadFile(f) }
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 18).fill(app.theme.card)
                    if let img = app.payloadImage(f) {
                        Image(uiImage: img).resizable().scaledToFill()
                            .frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
                    } else {
                        Image(systemName: app.payloadSymbol(f)).font(.system(size: 34))
                            .foregroundColor(app.theme.accent)
                    }
                    if app.payloadSending == f.id {
                        Color.black.opacity(0.55)
                        ProgressView().tint(.white)
                    }
                }
                .aspectRatio(1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 18))
                Text(app.payloadName(f)).font(.caption).lineLimit(2).multilineTextAlignment(.center)
                    .foregroundColor(app.theme.text)
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button { editing = f } label: { Label("Изменить имя и иконку", systemImage: "pencil") }
            if !f.remote {
                Button(role: .destructive) { app.deleteLocalPayload(f) } label: { Label("Удалить с телефона", systemImage: "trash") }
            }
        }
    }
}

struct PayloadEditor: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.dismiss) private var dismiss
    let file: PayloadFile
    @State private var name = ""
    @State private var symbol = "bolt.fill"
    @State private var picked: PhotosPickerItem?
    @State private var newImage: UIImage?
    @State private var clearImage = false

    private let symbols = ["bolt.fill", "gamecontroller.fill", "terminal.fill", "wrench.and.screwdriver.fill",
                           "gearshape.fill", "folder.fill", "shippingbox.fill", "key.fill", "lock.open.fill",
                           "cpu", "externaldrive.fill", "network", "wifi", "play.fill", "star.fill", "flame.fill",
                           "bolt.shield.fill", "hammer.fill", "antenna.radiowaves.left.and.right", "ladybug.fill"]

    var body: some View {
        NavigationStack {
            Form {
                Section("Название") {
                    TextField(file.name, text: $name)
                }
                Section("Иконка") {
                    HStack {
                        Spacer()
                        preview
                        Spacer()
                    }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 5), spacing: 14) {
                        ForEach(symbols, id: \.self) { s in
                            Button {
                                symbol = s
                                newImage = nil
                                clearImage = true
                            } label: {
                                Image(systemName: s).font(.title2)
                                    .frame(width: 44, height: 44)
                                    .background((symbol == s && newImage == nil && (clearImage || app.payloadImage(file) == nil)) ? app.theme.accent.opacity(0.3) : Color.clear)
                                    .cornerRadius(10)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    PhotosPicker(selection: $picked, matching: .images) {
                        Label("Выбрать фото", systemImage: "photo")
                    }
                }
                Section {
                    Button("Сбросить оформление", role: .destructive) {
                        app.resetPayloadStyle(file)
                        dismiss()
                    }
                }
            }
            .navigationTitle("Оформление")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") {
                        app.setPayloadStyle(file, name: name, symbol: symbol, image: newImage, clearImage: clearImage)
                        dismiss()
                    }
                }
            }
            .onAppear {
                name = app.payloadMeta[file.id]?.name ?? ""
                symbol = app.payloadSymbol(file)
            }
            .onChange(of: picked) { item in
                guard let item = item else { return }
                Task {
                    if let d = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: d) {
                        newImage = img
                        clearImage = false
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var preview: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 18).fill(app.theme.card)
            if let img = newImage ?? (clearImage ? nil : app.payloadImage(file)) {
                Image(uiImage: img).resizable().scaledToFill().frame(width: 84, height: 84).clipped()
            } else {
                Image(systemName: symbol).font(.system(size: 36)).foregroundColor(app.theme.accent)
            }
        }
        .frame(width: 84, height: 84)
        .clipShape(RoundedRectangle(cornerRadius: 18))
    }
}
