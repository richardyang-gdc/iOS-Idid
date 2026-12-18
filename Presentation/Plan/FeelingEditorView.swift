import SwiftUI
import UIKit
import AVFoundation
import PhotosUI
import RyUI

/// 感受编辑页的呈现目标。两种 target 共用同一套 UI，只在读写与标题上分流：
/// - `.day`：计划级当日感受，daily_feelings 表，dayKey + planID 联合唯一，一计划一天一份。
/// - `.action`：某动作在某天的当下感受，action_feelings 表，一天一动作一份，
///   带计划/动作快照名与连续情绪值，为后续影片生成留数据。
enum FeelingEditorTarget: Sendable, Identifiable, Hashable {
    case day(dayKey: String, planID: String, planName: String)
    case action(
        dayKey: String,
        planID: String,
        actionID: String,
        planName: String,
        actionName: String
    )

    /// 供 navigationDestination(item:) 区分目标：同一天里「当日感受」与各动作互不冲突。
    var id: String {
        switch self {
        case .day(let dayKey, let planID, _): return "day-\(dayKey)-\(planID)"
        case .action(let dayKey, let planID, let actionID, _, _):
            return "action-\(dayKey)-\(planID)-\(actionID)"
        }
    }
}

/// 动作感受的联合键（与 action_feelings 表口径一致）：供列表一次性判断空心/实心图标。
enum ActionFeelingKey {
    static func make(planID: String, actionID: String) -> String {
        "\(planID)|\(actionID)"
    }
}

/// 动作行的「当下感受」入口图标：未记录=线条，已记录=填充，统一 .secondary 灰色。
/// 与动作编辑页提醒语图标（bubble / bubble.fill + .secondary）同一套系统写法。
struct ActionFeelingIcon: View {
    let hasFeeling: Bool

    var body: some View {
        Image(systemName: hasFeeling ? "heart.text.square.fill" : "heart.text.square")
            .foregroundStyle(.secondary)
    }
}

/// 照片相关提示：相机权限被拒、导入失败、保存失败。
private enum PhotoAlert: String, Identifiable {
    case cameraDenied
    case importFailed
    case saveFailed

    var id: String { rawValue }
}

/// 「当下感受 / 当日感受」编辑页。以 push 方式从计划页动作行或足印页进入。
/// - 顶部圆形：圆心实色 + 向外光晕，颜色随情绪值连续渐变（已授权自绘）。
/// - 圆形下方情绪词：按五档跳变，跟随 `.primary`。
/// - 系统 Slider：浅灰轨道 + 系统默认滑块，不随情绪变色、不吸附五档。
/// - 文本可换行；右上角打勾保存，系统返回 / 左缘右划均不保存。
struct FeelingEditorView: View {
    private let container: AppContainer
    private let target: FeelingEditorTarget
    @Environment(\.dismiss) private var dismiss

    @State private var moodValue = 0.5
    @State private var text = ""
    /// 首次创建时间：编辑已存在的记录时保留，不因覆盖而重置。
    @State private var createdAt = Date()
    @State private var isLoading = true
    @State private var hadFeeling = false
    /// 载入完成时的初始值：与当前值比较，判断返回时是否需要提示放弃修改。
    @State private var initialMoodValue = 0.5
    @State private var initialText = ""
    @State private var showDiscardAlert = false

    // MARK: 照片附件状态
    /// 当前草稿里的照片顺序。
    @State private var photos: [FeelingPhoto] = []
    /// 载入时已持久化的照片：用于判断修改、保存后清理被移除的旧文件。
    @State private var initialPhotos: [FeelingPhoto] = []
    /// 本次编辑新写入磁盘、尚未保存的照片 id：放弃离开时需清理文件。
    @State private var unsavedPhotoIDs: Set<String> = []
    @State private var photoPickerItems: [PhotosPickerItem] = []
    @State private var showPhotoSourceDialog = false
    @State private var showLibraryPicker = false
    @State private var showCamera = false
    @State private var previewRequest: PhotoPreviewRequest?
    @State private var isImportingPhotos = false
    @State private var photoAlert: PhotoAlert?

    init(container: AppContainer, target: FeelingEditorTarget) {
        self.container = container
        self.target = target
    }

    /// 粘贴进来的内容在这一层统一截断到上限，输入时计数也会同步更新。
    /// 两种感受共用同一个字符上限，统一走 DailyFeeling 的截断口径。
    private var textBinding: Binding<String> {
        Binding(
            get: { text },
            set: { text = DailyFeeling.truncatedText($0) }
        )
    }

    /// 当日感受与动作当下感受用不同标题，用户可明确区分当前在记哪一种。
    private var titleKey: String {
        switch target {
        case .day: return "How you feel today"
        case .action: return "How you feel"
        }
    }

    private var clearConfirmTitleKey: String {
        switch target {
        case .day: return "Clear today's feeling"
        case .action: return "Clear current feeling"
        }
    }

    var body: some View {
        listWithSubtitle
        .toolbar {
            // 与其它页一致：系统对勾按钮，图标颜色由系统按主题渲染，不写死颜色。
            ToolbarItem(placement: .confirmationAction) {
                Button {
                    Task { await save() }
                } label: {
                    Image("DoneCheckmark")
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 20, height: 20)
                }
                .accessibilityLabel(Text(String(localized: "Save")))
            }
        }
        .opacity(isLoading ? 0 : 1)
        .discardChangesGuard(
            hasChanges: hasUnsavedChanges,
            isPresented: $showDiscardAlert
        ) {
            discardUnsavedPhotos()
            dismiss()
        }
        .photosPicker(
            isPresented: $showLibraryPicker,
            selection: $photoPickerItems,
            maxSelectionCount: remainingPhotoSlots,
            matching: .images
        )
        .onChange(of: photoPickerItems) { _, items in
            guard !items.isEmpty else { return }
            photoPickerItems = []
            Task { await addPickedPhotos(items) }
        }
        .confirmationDialog(
            Text("Add photo"),
            isPresented: $showPhotoSourceDialog,
            titleVisibility: .visible
        ) {
            if isCameraAvailable {
                Button(String(localized: "Take photo")) { requestCamera() }
            }
            Button(String(localized: "Choose from library")) { showLibraryPicker = true }
            Button(String(localized: "Cancel"), role: .cancel) {}
        }
        .fullScreenCover(isPresented: $showCamera) {
            CameraImagePicker(
                onCapture: { image in
                    showCamera = false
                    Task { await addCapturedImage(image) }
                },
                onCancel: { showCamera = false }
            )
            .ignoresSafeArea()
        }
        .fullScreenCover(item: $previewRequest) { request in
            PhotoPreviewController(urls: request.urls, initialIndex: request.initialIndex)
                .ignoresSafeArea()
        }
        .alert(item: $photoAlert) { alert in
            switch alert {
            case .cameraDenied:
                return Alert(
                    title: Text("Camera access needed"),
                    message: Text("Allow camera access in Settings to take photos for your feeling."),
                    primaryButton: .default(Text("Open Settings")) { openSystemSettings() },
                    secondaryButton: .cancel(Text("Cancel"))
                )
            case .importFailed:
                return Alert(
                    title: Text("Couldn't add photo"),
                    message: Text("This photo couldn't be added. Please try another one."),
                    dismissButton: .default(Text("OK"))
                )
            case .saveFailed:
                return Alert(
                    title: Text("Couldn't save changes"),
                    message: Text("Please try again."),
                    dismissButton: .default(Text("OK"))
                )
            }
        }
        .task {
            await load()
            isLoading = false
        }
    }

    /// 导航标题下方副标题：动作感受显示动作名，当日感受显示计划名，统一用直角括号。
    /// 名称为空（如尚无计划）时不显示副标题，导航头保持原样。
    private var subtitleName: String {
        switch target {
        case .day(_, _, let planName): return planName
        case .action(_, _, _, _, let actionName): return actionName
        }
    }

    @ViewBuilder
    private var listWithSubtitle: some View {
        if subtitleName.isEmpty {
            feelingList
                .navigationTitle(LocalizedStringKey(titleKey))
                .navigationBarTitleDisplayMode(.inline)
        } else {
            feelingList
                .navigationTitle(LocalizedStringKey(titleKey))
                .navigationBarTitleDisplayMode(.inline)
                .navigationSubtitle(Text(verbatim: "「\(subtitleName)」"))
        }
    }

    private var feelingList: some View {
        List {
            Section {
                VStack(spacing: 24) {
                    moodOrb
                    moodWord
                    sliderRow
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
            }

            Section {
                // 系统原生多行输入框：与计划/动作里的备注写法一致，允许手动换行。
                VStack(alignment: .leading, spacing: 4) {
                    TextField(String(localized: "A thought about now (optional)"), text: textBinding, axis: .vertical)
                        .textFieldStyle(.plain)
                        .lineLimit(3...8)

                    // 计数放在输入框下方、框外右对齐，不占用输入区宽度。
                    Text(verbatim: "(\(text.count) / \(DailyFeeling.maxTextLength))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .accessibilityHidden(true)
                }
            }

            Section {
                photoSectionContent
            } header: {
                HStack(spacing: 0) {
                    Text("Photos")
                    Spacer()
                    Text(verbatim: "\(photos.count) / \(FeelingPhoto.maxCount)")
                        .monospacedDigit()
                }
                .textCase(nil)
            } footer: {
                if !photos.isEmpty {
                    Text("Tap a photo to view it; tap ＋ to take a photo or choose from your library.")
                }
            }

            if hadFeeling {
                Section {
                    // 第二种确认：系统 Menu 气泡，锚定本行弹出，点气泡外即取消。
                    ConfirmMenu(
                        confirmTitle: LocalizedStringKey(clearConfirmTitleKey)
                    ) {
                        Task { await clearFeeling() }
                    } label: {
                        Text(String(localized: "Clear feeling"))
                            .frame(maxWidth: .infinity, alignment: .center)
                            .contentShape(Rectangle())
                    }
                }
            }
        }
    }

    /// 是否存在尚未保存的修改：情绪值或文字相对载入值发生变化即视为有修改。
    private var hasUnsavedChanges: Bool {
        guard !isLoading else { return false }
        return moodValue != initialMoodValue || text != initialText || photos != initialPhotos
    }

    // MARK: - 圆形 + 光晕（自绘，已授权）

    private var moodOrb: some View {
        let hex = MoodPalette.interpolatedHex(at: moodValue)
        let color = Color(hex: hex)
        return ZStack {
            // 外层光晕：中心色带透明度向外扩散。
            Circle()
                .fill(
                    RadialGradient(
                        colors: [color.opacity(0.55), color.opacity(0.18), color.opacity(0)],
                        center: .center,
                        startRadius: 0,
                        endRadius: 150
                    )
                )
                .frame(width: 300, height: 300)
                .allowsHitTesting(false)
            // 内层实心圆。
            Circle()
                .fill(color)
                .frame(width: 170, height: 170)
        }
        .frame(height: 300)
    }

    private var moodWord: some View {
        Text(LocalizedStringKey(MoodBand(moodValue: moodValue).localizationKey))
            .font(.title2.weight(.medium))
            .foregroundStyle(.primary)
            .animation(nil, value: moodValue) // 文字按档位跳变，不做逐帧动画
    }

    // MARK: - 滑条

    private var sliderRow: some View {
        VStack(spacing: 8) {
            // 系统 Slider：tint 只改轨道填充色，把系统默认蓝色改成浅灰，不改白色 thumb。
            // iOS 26 无改 thumb 形状的原生 API，thumb 保持系统样式。
            Slider(value: $moodValue, in: 0...1)
                .tint(Color(uiColor: .systemGray4))
            HStack {
                Text(String(localized: "Very sad"))
                Spacer()
                Text(String(localized: "Very happy"))
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 8)
    }

    // MARK: - 数据

    /// 按 target 读取已有感受；两种表互不干扰。
    private func load() async {
        switch target {
        case .day(let dayKey, let planID, _):
            if let existing = try? await container.feelingRepo.feeling(on: dayKey, planID: planID) {
                moodValue = existing.moodValue
                text = existing.text
                photos = existing.photos
                createdAt = existing.createdAt
                hadFeeling = true
            }
        case .action(let dayKey, let planID, let actionID, _, _):
            if let existing = try? await container.feelingRepo.actionFeeling(
                dayKey: dayKey, planID: planID, actionID: actionID
            ) {
                moodValue = existing.moodValue
                text = existing.text
                photos = existing.photos
                createdAt = existing.createdAt
                hadFeeling = true
            }
        }
        // 基线取载入后的值：打开已有记录但未改动、或新建后直接返回，都不弹确认。
        initialMoodValue = moodValue
        initialText = text
        initialPhotos = photos
    }

    private func save() async {
        let removedPhotos = initialPhotos.filter { initial in
            !photos.contains(where: { $0.id == initial.id })
        }
        do {
            switch target {
            case .day(let dayKey, let planID, let planName):
                let feeling = DailyFeeling(
                    dayKey: dayKey,
                    planID: planID,
                    planName: planName,
                    moodValue: moodValue,
                    text: text,
                    photos: photos,
                    createdAt: createdAt
                )
                try await container.feelingRepo.save(feeling)
            case .action(let dayKey, let planID, let actionID, let planName, let actionName):
                let feeling = ActionFeeling(
                    dayKey: dayKey,
                    planID: planID,
                    actionID: actionID,
                    planName: planName,
                    actionName: actionName,
                    moodValue: moodValue,
                    text: text,
                    photos: photos,
                    createdAt: createdAt
                )
                try await container.feelingRepo.saveActionFeeling(feeling)
            }
        } catch {
            photoAlert = .saveFailed
            return
        }
        // 感受已落库：本次新增照片转为正式引用；被移除的旧照片文件随后清理。
        unsavedPhotoIDs.removeAll()
        initialPhotos = photos
        deletePhotoFiles(removedPhotos)
        dismiss()
    }

    private func clearFeeling() async {
        do {
            switch target {
            case .day(let dayKey, let planID, _):
                try await container.feelingRepo.delete(dayKey: dayKey, planID: planID)
            case .action(let dayKey, let planID, let actionID, _, _):
                try await container.feelingRepo.deleteActionFeeling(
                    dayKey: dayKey, planID: planID, actionID: actionID
                )
            }
        } catch {
            photoAlert = .saveFailed
            return
        }
        // 记录删除成功后再清文件：覆盖已保存的、已移除但仍在盘上的、以及本次新增的。
        let allPhotos = uniquePhotos(initialPhotos + photos)
        unsavedPhotoIDs.removeAll()
        deletePhotoFiles(allPhotos)
        dismiss()
    }

    // MARK: - 照片附件

    private static let photoColumns = Array(
        repeating: GridItem(.flexible(), spacing: 8),
        count: 4
    )

    private var remainingPhotoSlots: Int {
        max(1, FeelingPhoto.maxCount - photos.count)
    }

    private var isCameraAvailable: Bool {
        UIImagePickerController.isSourceTypeAvailable(.camera)
    }

    @ViewBuilder
    private var photoSectionContent: some View {
        if photos.isEmpty {
            emptyPhotoButton
        } else {
            LazyVGrid(columns: Self.photoColumns, spacing: 8) {
                ForEach(Array(photos.enumerated()), id: \.element.id) { index, photo in
                    photoThumbnail(photo, index: index)
                }
                if photos.count < FeelingPhoto.maxCount {
                    addPhotoTile
                }
            }
            .padding(.vertical, 4)
        }
    }

    private var emptyPhotoButton: some View {
        Button {
            showPhotoSourceDialog = true
        } label: {
            VStack(spacing: 6) {
                if isImportingPhotos {
                    ProgressView()
                } else {
                    Image(systemName: "photo")
                        .font(.title3)
                }
                Text("Add photo")
                    .font(.subheadline)
            }
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .frame(height: 84)
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        Color.secondary.opacity(0.45),
                        style: StrokeStyle(lineWidth: 1, dash: [5, 4])
                    )
            }
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isImportingPhotos)
        .accessibilityLabel(Text("Add photo"))
    }

    private var addPhotoTile: some View {
        Button {
            showPhotoSourceDialog = true
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        Color.secondary.opacity(0.45),
                        style: StrokeStyle(lineWidth: 1, dash: [4, 4])
                    )
                if isImportingPhotos {
                    ProgressView()
                } else {
                    Image(systemName: "plus")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isImportingPhotos)
        .accessibilityLabel(Text("Add photo"))
    }

    private func photoThumbnail(_ photo: FeelingPhoto, index: Int) -> some View {
        let thumbnailURL = container.photoStore.thumbnailURL(for: photo)
        return ZStack(alignment: .topTrailing) {
            Button {
                openPreview(startingAt: photo)
            } label: {
                FeelingPhotoThumbnailView(url: thumbnailURL)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Photo \(index + 1)"))

            Button {
                removePhoto(photo)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 18))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, Color.black.opacity(0.55))
                    .padding(3)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Remove photo"))
        }
    }

    private func addPickedPhotos(_ items: [PhotosPickerItem]) async {
        guard !isImportingPhotos else { return }
        isImportingPhotos = true
        defer { isImportingPhotos = false }

        var failed = false
        for item in items {
            guard photos.count < FeelingPhoto.maxCount else { break }
            guard let data = try? await item.loadTransferable(type: Data.self) else {
                failed = true
                continue
            }
            do {
                let photo = try await processAndStorePhoto(data)
                photos.append(photo)
                unsavedPhotoIDs.insert(photo.id)
            } catch {
                failed = true
            }
        }
        if failed {
            photoAlert = .importFailed
        }
    }

    private func addCapturedImage(_ image: UIImage) async {
        guard photos.count < FeelingPhoto.maxCount, !isImportingPhotos else { return }
        guard let data = image.jpegData(compressionQuality: 0.95) else {
            photoAlert = .importFailed
            return
        }
        isImportingPhotos = true
        defer { isImportingPhotos = false }
        do {
            let photo = try await processAndStorePhoto(data)
            photos.append(photo)
            unsavedPhotoIDs.insert(photo.id)
        } catch {
            photoAlert = .importFailed
        }
    }

    private func processAndStorePhoto(_ data: Data) async throws -> FeelingPhoto {
        let store = container.photoStore
        return try await Task.detached(priority: .userInitiated) {
            try store.save(imageData: data)
        }.value
    }

    private func removePhoto(_ photo: FeelingPhoto) {
        photos.removeAll { $0.id == photo.id }
        guard unsavedPhotoIDs.remove(photo.id) != nil else { return }
        deletePhotoFiles([photo])
    }

    private func openPreview(startingAt photo: FeelingPhoto) {
        let store = container.photoStore
        let available = photos.filter {
            FileManager.default.fileExists(atPath: store.originalURL(for: $0).path)
        }
        guard let firstIndex = available.firstIndex(where: { $0.id == photo.id }) else {
            previewRequest = PhotoPreviewRequest(
                urls: [store.originalURL(for: photo)],
                initialIndex: 0
            )
            return
        }
        previewRequest = PhotoPreviewRequest(
            urls: available.map { store.originalURL(for: $0) },
            initialIndex: firstIndex
        )
    }

    private func requestCamera() {
        guard isCameraAvailable else { return }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            showCamera = true
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                Task { @MainActor in
                    if granted {
                        showCamera = true
                    } else {
                        photoAlert = .cameraDenied
                    }
                }
            }
        case .denied, .restricted:
            photoAlert = .cameraDenied
        @unknown default:
            photoAlert = .cameraDenied
        }
    }

    private func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    /// 放弃编辑离开：只删本次新增、尚未保存进记录的照片文件；已保存过的照片保持不动。
    private func discardUnsavedPhotos() {
        guard !unsavedPhotoIDs.isEmpty else { return }
        let ids = unsavedPhotoIDs
        let toDelete = photos.filter { ids.contains($0.id) }
        unsavedPhotoIDs.removeAll()
        deletePhotoFiles(toDelete)
    }

    private func deletePhotoFiles(_ photos: [FeelingPhoto]) {
        guard !photos.isEmpty else { return }
        let store = container.photoStore
        Task.detached(priority: .utility) {
            store.delete(photos)
        }
    }

    private func uniquePhotos(_ list: [FeelingPhoto]) -> [FeelingPhoto] {
        var seen = Set<String>()
        return list.filter { seen.insert($0.id).inserted }
    }
}
