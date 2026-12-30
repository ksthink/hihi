#!/usr/bin/env python3
"""CI 검사 — push 마다 GitHub Actions 가 돌린다(.github/workflows/ci.yml). 로컬에서도 같다:

    python3 scripts/ci_check.py

표준 라이브러리 + node 만 쓴다(.venv 불필요). 검사 여섯 가지:

1. 파이썬 문법     — 저장소의 *.py 전부 컴파일. EC2 에서 git pull 뒤 관리자 서버가 안 뜨는 걸 미리 막는다.
2. JS 문법         — 저장소의 *.js·*.mjs 전부 `node --check`. 웹은 main push 즉시 Vercel 이 배포한다.
3. JSON            — 저장소의 *.json·*.geojson 전부 파싱. 관리자 데이터가 곧 앱 화면이다.
4. 표시설정       — spot/poi-display 가 관리자 서버 검증(BMP 기호·zoom·size·분류)을 통과하는지,
                     그리고 기본값이 admin_server.py·app.js·basemap-style.js·gen-style.mjs 에서 같은지.
5. 대기질 로직 일치 — 권역 판정이 `api/air.js`(Vercel)와 `scripts/admin_server.py`(EC2)에 두 벌 있다.
                     같은 입력에 같은 답을 내는지 비교하고, 초안의 `지역`이 예보 권역으로 풀리는지 본다
                     (`전라북도 정읍시` 처럼 정식 명칭이면 예보가 조용히 사라진다 — 2026-09-09 실측).
6. 계약 v1         — 웹·iOS·관리자가 공유하는 데이터 모양(contracts/v1/). 상세는 scripts/contract_check.py.
"""
import glob
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "scripts"))

# 에어코리아 일별 예보(getMinuDustFrcstDspth)의 권역 이름. 여기 없는 이름은 예보 문자열에서 못 찾는다.
AIR_FORECAST_REGIONS = {
    "서울", "인천", "경기북부", "경기남부", "영서", "영동", "대전", "세종", "충남", "충북",
    "광주", "전북", "전남", "부산", "대구", "울산", "경북", "경남", "제주",
}

failures = []


def fail(check, msg):
    failures.append(f"[{check}] {msg}")


def tracked(*patterns):
    out = subprocess.run(["git", "ls-files", "-z", "--", *patterns], cwd=ROOT,
                         capture_output=True, check=True).stdout.decode()
    return [p for p in out.split("\0") if p and os.path.exists(os.path.join(ROOT, p))]


def check_python():
    files = tracked("*.py")
    for f in files:
        try:
            with open(os.path.join(ROOT, f), "rb") as fh:
                compile(fh.read(), f, "exec")       # .pyc 를 남기지 않는다
        except (SyntaxError, ValueError) as e:
            fail("python", f"{f}: {e}")
    return len(files)


ESM_RE = re.compile(r"^\s*(?:import\s*[\w{*\"'(]|export\s)", re.M)


def check_js():
    # ⚠️ `node --check x.js` 는 import/export 가 있는 파일의 문법 오류를 **잡지 못하고 0 으로 끝난다**
    #    (Node 22 모듈 자동 판별: CJS 파싱이 실패하면 ESM 으로 넘기는데 --check 는 그 결과를 안 본다.
    #    2026-12-30 실측 — 웹 파일 대부분이 검사된 척만 했다). ESM 은 임시 .mjs 사본으로 검사한다.
    files = tracked("*.js", "*.mjs")
    with tempfile.TemporaryDirectory() as tmp:
        for f in files:
            path = os.path.join(ROOT, f)
            target = path
            if f.endswith(".js") and ESM_RE.search(open(path, encoding="utf-8").read()):
                target = os.path.join(tmp, f.replace("/", "__") + ".mjs")
                shutil.copyfile(path, target)
            r = subprocess.run(["node", "--check", target], cwd=ROOT, capture_output=True, text=True)
            if r.returncode:
                fail("js", f"{f}:\n" + r.stderr.strip().replace(target, f))
    return len(files)


def check_json():
    files = tracked("*.json", "*.geojson")
    for f in files:
        try:
            with open(os.path.join(ROOT, f), encoding="utf-8") as fh:
                json.load(fh)
        except (ValueError, UnicodeDecodeError) as e:
            fail("json", f"{f}: {e}")
    return len(files)


def js_object_literal(path, name):
    """JS 파일에서 `const NAME = { … };` 객체 리터럴을 꺼내 값으로 돌려준다(코드 실행 없이 리터럴만)."""
    src = open(os.path.join(ROOT, path), encoding="utf-8").read()
    m = re.search(r"(?:export\s+)?const\s+" + re.escape(name) + r"\s*=\s*\{", src)
    if not m:
        raise RuntimeError(f"{path} 에서 {name} 를 못 찾았다")
    i, depth = m.end() - 1, 0
    for j in range(i, len(src)):
        depth += {"{": 1, "}": -1}.get(src[j], 0)
        if depth == 0:
            break
    r = subprocess.run(["node", "-e", "const vm=require('vm');process.stdout.write(JSON.stringify("
                        "vm.runInNewContext('('+process.argv[1]+')')))", src[i:j + 1]],
                       capture_output=True, text=True)
    if r.returncode:
        raise RuntimeError(f"{path} {name}: {r.stderr.strip()}")
    return json.loads(r.stdout)


def check_display():
    """관리자 표시설정 — 서버 검증 함수를 그대로 통과하는지 + 기본값이 세 곳에서 같은지."""
    from admin_server import _norm_display_cfg, SPOT_DISPLAY_DEFAULT, POI_DISPLAY_DEFAULT

    # ① 저장된 설정이 서버가 받아 주는 값인지(BMP 기호·zoom·size·분류 이름). 손으로 고친 파일이나
    #    검증이 생기기 전 값이 섞여 있으면 여기서 잡힌다.
    for name, defaults in (("spot-display.json", SPOT_DISPLAY_DEFAULT),
                           ("poi-display.json", POI_DISPLAY_DEFAULT)):
        with open(os.path.join(ROOT, "admin_data", name), encoding="utf-8") as fh:
            cats = json.load(fh).get("categories", {})
        try:
            _norm_display_cfg(cats, defaults)
        except ValueError as e:
            fail("display", f"admin_data/{name}: {e}")

    # ② 기본값 — 서버(admin_server.py)·웹(app.js·basemap-style.js)·iOS 빌드(gen-style.mjs)에
    #    따로 적혀 있다("일치 유지" 주석만 있었다). 설정 파일이 없을 때 이 값이 화면이 된다.
    pairs = [
        ("SPOT_DISPLAY_DEFAULT", SPOT_DISPLAY_DEFAULT, "app.js", "SPOT_DISPLAY_DEFAULT"),
        ("SPOT_DISPLAY_DEFAULT", SPOT_DISPLAY_DEFAULT, "ios/gen-style.mjs", "SPOT_DEFAULT"),
        ("POI_DISPLAY_DEFAULT", POI_DISPLAY_DEFAULT, "basemap-style.js", "POI_DISPLAY_DEFAULT"),
    ]
    for py_name, py_val, js_path, js_name in pairs:
        js_val = js_object_literal(js_path, js_name)
        py_cats = py_val["categories"]
        if js_val != py_cats:
            diff = sorted(set(js_val) ^ set(py_cats)) or [
                k for k in py_cats if js_val.get(k) != py_cats[k]]
            fail("display", f"{js_path} {js_name} ≠ admin_server.py {py_name} — 다른 분류: {diff}")
    return len(pairs)


def js_air_functions(cases):
    """api/air.js 의 권역 함수를 핸들러 실행 없이 꺼내 cases 를 돌린다."""
    script = r"""
const fs = require("fs"), vm = require("vm");
const src = fs.readFileSync("api/air.js", "utf8");
const mod = { exports: {} };
const ctx = vm.createContext({
  module: mod, exports: mod.exports, console, URLSearchParams, Date, Math, JSON, process,
  require: (p) => (p === "./_stations.json" ? [] : require(p)),
  fetch: () => { throw new Error("CI: 네트워크 금지"); },
});
vm.runInContext(src + "\n;globalThis.__t = { forecastRegion, weekRegion, pickRegion, MAX_KM," +
  " north: [...GYEONGGI_NORTH].sort(), east: [...GANGWON_EAST].sort() };", ctx);
const t = ctx.__t, c = JSON.parse(process.argv[1]);
process.stdout.write(JSON.stringify({
  region: c.region.map((r) => t.forecastRegion(r) ?? null),
  week: c.week.map((r) => t.weekRegion(r) ?? null),
  pick: c.pick.map(([s, r]) => t.pickRegion(s, r) ?? null),
  maxKm: t.MAX_KM, north: t.north, east: t.east,
}));
"""
    r = subprocess.run(["node", "-e", script, json.dumps(cases, ensure_ascii=False)],
                       cwd=ROOT, capture_output=True, text=True)
    if r.returncode:
        raise RuntimeError(r.stderr.strip())
    return json.loads(r.stdout)


def check_air_parity():
    from admin_server import AdminHandler as H

    drafts = sorted(glob.glob(os.path.join(ROOT, "admin_data", "*", "draft.json")))
    draft_regions = []
    for p in drafts:
        with open(p, encoding="utf-8") as fh:
            m = json.load(fh).get("mountain", {})
        draft_regions.append((os.path.relpath(p, ROOT), m.get("name"), m.get("region") or ""))

    cases = {
        "region": ["서울 강북", "인천 계양", "경기 고양", "경기 수원", "경기", "강원 강릉",
                   "강원 정선", "강원", "전북 정읍", "전라북도 정읍시", "제주", "제주특별자치도",
                   "충남 예산", "", "   ", "  경기   파주  "] + [r for _, _, r in draft_regions],
        "week": ["영동", "영서", "서울", "경기북부", None],
        "pick": [["서울 : 좋음,인천 : 보통", "인천"], ["서울 : 낮음, 인천 : 낮음", "서울"],
                 ["영동 : 나쁨,영서 : 보통", "영서"], ["서울 : 좋음", "부산"], ["", "서울"],
                 ["서울 : 좋음", None], ["깨진문자열", "서울"]],
    }
    js = js_air_functions(cases)
    py = {
        "region": [H._air_forecast_region(r) for r in cases["region"]],
        "week": [H._air_week_region(r) for r in cases["week"]],
        "pick": [H._air_pick_region(s, r) for s, r in cases["pick"]],
        "maxKm": H._AIR_MAX_KM,
        "north": sorted(H._GYEONGGI_NORTH),
        "east": sorted(H._GANGWON_EAST),
    }
    for key in ("region", "week", "pick"):
        for inp, a, b in zip(cases[key], js[key], py[key]):
            if a != b:
                fail("air", f"{key}({inp!r}): api/air.js={a!r} ≠ admin_server.py={b!r}")
    if float(js["maxKm"]) != float(py["maxKm"]):
        fail("air", f"최대 거리: api/air.js MAX_KM={js['maxKm']} ≠ admin_server.py _AIR_MAX_KM={py['maxKm']}")
    for key, label in (("north", "경기북부 시군"), ("east", "강원영동 시군")):
        if js[key] != py[key]:
            fail("air", f"{label} 목록이 다르다: api/air.js={js[key]} ≠ admin_server.py={py[key]}")

    for path, name, region in draft_regions:
        reg = H._air_forecast_region(region)
        if reg not in AIR_FORECAST_REGIONS:
            fail("air", f"{path} ({name}) 지역 {region!r} → 권역 {reg!r}: 에어코리아 권역이 아니라 "
                        "미세먼지 예보가 비게 된다. `전북 정읍` 처럼 시도 약칭 + 시군으로 적을 것")
    return len(cases["region"]) + len(cases["week"]) + len(cases["pick"]), len(draft_regions)


def check_contract():
    import contract_check
    errs, n = contract_check.run()
    for e in errs:
        fail("contract", e)
    return f"기준 파일 {n['golden']}개 · 초안 {n['drafts']}산 · 소비 쪽 {n['consumers']}곳"


def main():
    steps = [
        ("파이썬 문법", lambda: f"{check_python()}개 파일"),
        ("JS 문법", lambda: f"{check_js()}개 파일"),
        ("JSON", lambda: f"{check_json()}개 파일"),
        ("표시설정", lambda: f"설정 2개 · 기본값 비교 {check_display()}쌍"),
        ("대기질 로직 일치", lambda: "비교 {} 건 · 초안 지역 {} 산".format(*check_air_parity())),
        ("계약 v1", check_contract),
    ]
    for title, run in steps:
        before = len(failures)
        try:
            detail = run()
        except Exception as e:  # 검사 자체가 깨진 것도 실패다
            fail(title, f"검사 실행 실패: {e!r}")
            detail = "실행 실패"
        mark = "✅" if len(failures) == before else "❌"
        print(f"{mark} {title} — {detail}")

    if failures:
        print(f"\n실패 {len(failures)}건:")
        for f in failures:
            print(" ·", f)
        sys.exit(1)
    print("\n모두 통과")


if __name__ == "__main__":
    main()
