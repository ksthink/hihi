import SwiftUI
import PhotosUI

// 프로필 수정 — 닉네임(Supabase profiles) + 아바타 이미지(기기 로컬). 이미지 없으면 기본(person.circle).
struct ProfileEditView: View {
    @ObservedObject var auth: AuthStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    @State private var nickname = ""
    @State private var pickerItem: PhotosPickerItem?
    @State private var pickedImage: UIImage?     // 새로 고른(크롭 완료) 이미지 — 미저장
    @State private var removeImage = false        // 기본 이미지로 되돌림
    @State private var saving = false
    @State private var cropping: UIImage?         // 크롭 화면에 올릴 원본(선택 직후)
    @StateObject private var settings = ClimbSettings.shared   // 등반 배터리 모드(IOS.md §7-5)·루트 사진
    @State private var photoDenied = false                     // 루트 사진을 켰는데 권한이 없음

    // 미리보기 이미지 — 새로 고른 것 > (되돌림 아니면)현재 아바타 > 기본
    private var preview: UIImage? { pickedImage ?? (removeImage ? nil : auth.avatar) }
    private var hasImage: Bool { preview != nil }

    var body: some View {
        let t = Theme(scheme: scheme)
        NavigationStack {
            // ⚠️ ScrollView 필수 — 배터리 모드 설정(§7-5)이 들어오면서 내용이 한 화면을 넘겼다.
            //    예전 VStack + maxHeight 구조에서는 위(아바타가 내비바에 겹침)·아래(개발자 모드
            //    토글)가 잘려 손댈 수 없었다(2026-08-01 실기기 보고).
            ScrollView {
            VStack(spacing: 18) {
                // 아바타 미리보기
                Group {
                    if let img = preview {
                        Image(uiImage: img).resizable().scaledToFill()
                    } else {
                        Image(systemName: "person.circle.fill").resizable().scaledToFit().foregroundStyle(t.line)
                    }
                }
                .frame(width: 104, height: 104).clipShape(Circle())
                .overlay(Circle().strokeBorder(t.line))
                .padding(.top, 8)
                .onTapGesture { if let img = preview { cropping = img } }   // 기존 사진 다시 조정

                PhotosPicker(selection: $pickerItem, matching: .images) {
                    Text("사진 선택").font(.kakao(size: 14, weight: .semibold)).foregroundStyle(t.text)
                        .padding(.horizontal, 16).padding(.vertical, 8)
                        .background(t.surface, in: Capsule())
                        .overlay(Capsule().strokeBorder(t.line))
                }
                if hasImage {
                    Button("기본 이미지로") { pickedImage = nil; removeImage = true; pickerItem = nil }
                        .font(.kakao(size: 13)).foregroundStyle(t.muted)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("닉네임").font(.kakao(size: 12)).foregroundStyle(t.muted)
                    TextField("닉네임", text: $nickname)
                        .font(.kakao(size: 15)).foregroundStyle(t.text)
                        .padding(12)
                        .background(t.surface, in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(t.line))
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                .padding(.top, 4)

                Button {
                    saving = true
                    Task {
                        let img: UIImage? = removeImage ? nil : (pickedImage ?? auth.avatar)
                        _ = await auth.saveProfile(nickname: nickname, image: img, clearImage: removeImage)
                        saving = false; dismiss()
                    }
                } label: {
                    Text(saving ? "저장 중…" : "저장").font(.kakao(size: 15, weight: .bold))
                        .foregroundStyle(t.onAccent).frame(maxWidth: .infinity).padding(.vertical, 13)
                        .background(t.accent, in: RoundedRectangle(cornerRadius: 12))
                }
                .disabled(saving).padding(.top, 4)

                Divider().overlay(t.line).padding(.top, 8)
                batterySection(t)
                photoSection(t)

                DevGate().padding(.top, 6)   // DEVMODE — 개발자 모드 토글 (제거 시 이 줄 삭제)

                // 로그아웃은 맨 아래 — 파괴적 동작이라 저장·설정을 지나 마지막에 닿게 둔다.
                Divider().overlay(t.line).padding(.top, 8)
                Button { Task { await auth.signOut(); dismiss() } } label: {
                    Text("로그아웃").font(.kakao(size: 14, weight: .semibold)).foregroundStyle(t.text)
                }
                .padding(.top, 2)
            }
            .padding(20)
            .frame(maxWidth: .infinity)
            }
            .background(t.bg)
            .navigationTitle("프로필 수정").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    // 앱 폰트로 통일 — 기본 Button 라벨은 SF 라 "프로필 수정"과 서체가 어긋났다.
                    Button { dismiss() } label: {
                        Text("닫기").font(.kakao(size: 15)).foregroundStyle(t.text)
                    }
                }
            }
        }
        .onAppear { nickname = auth.nickname ?? "" }
        // (배터리 섹션은 아래 batterySection — 저장은 UserDefaults 즉시, 적용은 등반 시작 시점)
        .onChange(of: pickerItem) { item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let ui = UIImage(data: data) {
                    cropping = ui          // 바로 적용하지 않고 원형 크롭 화면으로
                }
            }
        }
        // 프로필 사진 조정 — 원형 가이드 안에서 위치·확대를 맞춘 뒤 적용.
        .fullScreenCover(isPresented: Binding(get: { cropping != nil },
                                              set: { if !$0 { cropping = nil } })) {
            if let src = cropping {
                AvatarCropView(image: src,
                               onCancel: { cropping = nil; pickerItem = nil },
                               onDone: { cropped in
                                   pickedImage = cropped; removeImage = false
                                   cropping = nil; pickerItem = nil
                               })
            }
        }
    }

    // MARK: 등반 배터리 모드 (IOS.md §7-5)
    // 라디오 3행 — 라벨 + 한 줄 설명. 초 단위·기술 용어는 노출하지 않는다.
    private func batterySection(_ t: Theme) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("등반 배터리").font(.kakao(size: 12)).foregroundStyle(t.muted)

            VStack(spacing: 0) {
                ForEach(BatteryMode.allCases) { m in
                    let on = settings.batteryMode == m
                    Button { settings.batteryMode = m } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: on ? "largecircle.fill.circle" : "circle")
                                .font(.system(size: 16))
                                .foregroundStyle(on ? t.text : t.line)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(m.label).font(.kakao(size: 14, weight: .semibold))
                                    .foregroundStyle(t.text)
                                Text(m.detail).font(.kakao(size: 11)).foregroundStyle(t.muted)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .multilineTextAlignment(.leading)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 10).padding(.horizontal, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if m != BatteryMode.allCases.last { Divider().overlay(t.line) }
                }
            }
            .background(t.elevated, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(t.line))

            // ⚠️ 필수 문구(IOS.md §7-5) — "절전은 기록이 성겨진다"는 오해를 막는다.
            //    스로틀은 화면 표시에만 걸리고 트랙·거리·고도는 무손실이다.
            Text("어느 모드에서도 등반 기록은 똑같이 저장됩니다. 화면 표시만 달라집니다.")
                .font(.kakao(size: 11)).foregroundStyle(t.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 루트 사진 — 켤 때 사진 권한을 묻고, 허용될 때만 켠다.
    private func photoSection(_ t: Theme) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("기록").font(.kakao(size: 12)).foregroundStyle(t.muted)
            Toggle(isOn: Binding(get: { settings.routePhotos }, set: { on in
                guard on else { settings.routePhotos = false; photoDenied = false; return }
                Task {
                    let ok = await RoutePhotos.requestAccess()
                    settings.routePhotos = ok; photoDenied = !ok
                }
            })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("루트에 사진 표시").font(.kakao(size: 14, weight: .semibold)).foregroundStyle(t.text)
                    Text("기록 루트에 그 산행 중 찍은 사진을 촬영 위치에 보여 줍니다.")
                        .font(.kakao(size: 11)).foregroundStyle(t.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .tint(t.text)
            // iOS 설정에서 사진 권한을 거둬 가면 켜진 채 조용히 아무것도 안 보인다 — 열 때 맞춘다.
            .onAppear {
                if settings.routePhotos && !RoutePhotos.hasAccess { settings.routePhotos = false; photoDenied = true }
            }
            .padding(.vertical, 10).padding(.horizontal, 12)
            .background(t.elevated, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(t.line))

            Text(photoDenied ? "사진 접근이 허용되지 않았습니다. 설정 앱 › 하이하잇 › 사진에서 허용해 주세요."
                             : "사진은 기기 밖으로 보내지 않습니다.")
                .font(.kakao(size: 11)).foregroundStyle(t.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
