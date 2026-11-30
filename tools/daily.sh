#!/bin/bash
# INNS 과제 레이더 매일 확인 스크립트 (저장소 안에 두어 컨테이너가 새로 만들어져도 유지됨)
#   daily.sh check                       IRIS 목록을 받아 NEW/CHANGED 항목과 접수중 건수를 출력
#   daily.sh detail <ancmId> <tab>       공고 상세 본문과 첨부 목록 출력
#   daily.sh known <id>...               확인한 공고 id를 known.txt에 추가
#   daily.sh publish <checked> <note> <newCount> [notices_dir]
#                                        data.json·all.json·known.txt를 갱신해 커밋·푸시
set -u
REPO=$(cd "$(dirname "$0")/.." && pwd)
KNOWN=$REPO/tools/known.txt
TODAY=$(TZ=Asia/Seoul date +%F)
W=/tmp/inns-radar-runs/$TODAY
case "${1:-}" in
check)
  mkdir -p "$W" && cd "$W" || exit 1
  ok=0; for t in 1 2 3 4; do curl -sS -m 30 -c cj -o /dev/null "https://www.iris.go.kr/contents/retrieveBsnsAncmBtinSituListView.do" && { ok=1; break; }; sleep 5; done
  [ $ok = 1 ] || { echo "IRIS_FAIL view"; exit 1; }
  get(){ for t in 1 2 3; do curl -sS -m 30 -b cj -X POST "https://www.iris.go.kr/contents/retrieveBsnsAncmBtinSituList.do" -d "ancmPrg=$1&pageIndex=$2" -o "$1-$2.json" && python3 -I -c "import json,sys;json.load(open(sys.argv[1]))" "$1-$2.json" 2>/dev/null && return 0; sleep 3; done; echo "IRIS_FAIL $1 $2"; return 1; }
  get ancmIng 1 || exit 1
  tp=$(python3 -I -c "import json;print(json.load(open('ancmIng-1.json'))['paginationInfo']['totalPageCount'])")
  for p in $(seq 2 "$tp"); do get ancmIng "$p"; done
  for p in 1 2 3; do get ancmPre "$p"; done
  echo "TODAY $TODAY"
  python3 -I - "$TODAY" "$KNOWN" "$REPO/data.json" <<'PY'
import json,glob,sys
today=sys.argv[1].replace('-','.')
known=set(open(sys.argv[2]).read().split())
mine={}
try:
    for x in json.load(open(sys.argv[3],encoding='utf-8'))['notices']:
        mine[x['ancmId']]=(x.get('deadline','')[:10].replace('-','.'),x.get('status',''))
except Exception as e: print('DATAJSON_WARN',e)
n=0; allx={}
for f in sorted(glob.glob('ancm*-*.json')):
    tab='접수중' if f.startswith('ancmIng') else '접수예정'
    for x in json.load(open(f))['listBsnsAncmBtinSitu']:
        e=x.get('rcveEndDe') or ''
        if tab=='접수예정' and (not e or e<today or e.startswith('9999')): continue
        if tab=='접수중': n+=1
        i=x['ancmId']
        if i not in allx:
            prg='ancmIng' if tab=='접수중' else 'ancmPre'
            allx[i]={"ancmId":i,"title":x['ancmTl'],"ministry":x.get('blngGovdSeNm',''),"agency":x.get('sorgnNm',''),"status":tab,"type":x.get('pbofrTpSeNmLst') or '',"ancmDate":x.get('ancmDe',''),"rcveStart":(x.get('rcveStrDe') or '').replace('.','-'),"deadline":e.replace('.','-'),"url":f"https://www.iris.go.kr/contents/retrieveBsnsAncmView.do?ancmId={i}&ancmPrg={prg}"}
        if i in mine and mine[i][1]!='마감' and (mine[i][0]!=e or mine[i][1]!=tab): print('CHANGED',i,tab,x.get('rcveStrDe'),e,'| was',mine[i])
        if i not in known and i not in mine: print('NEW',tab,i,x['ancmDe'],x.get('rcveStrDe'),e,x['blngGovdSeNm'],x['sorgnNm'],'|',x['ancmTl'])
print('ING_COUNT',n)
json.dump(list(allx.values()),open('all-list.json','w',encoding='utf-8'),ensure_ascii=False)
PY
  ;;
detail)
  mkdir -p "$W/detail" && cd "$W/detail" || exit 1
  tab=${3:-ancmIng}
  for t in 1 2 3; do curl -sS -m 40 -c cj -b cj -o "d$2.html" "https://www.iris.go.kr/contents/retrieveBsnsAncmView.do?ancmId=$2&ancmPrg=$tab" && [ -s "d$2.html" ] && break; sleep 3; done
  python3 -I - "d$2.html" <<'PY'
import re,html,sys
t=open(sys.argv[1],encoding='utf-8',errors='ignore').read()
s=re.sub(r'<(script|style)[^>]*>.*?</\1>','',t,flags=re.S); s=re.sub(r'<[^>]+>',' ',s); s=html.unescape(re.sub(r'\s+',' ',s))
i=s.find('공고명'); j=s.find('목록 -->',i); print(s[i:j if j>0 else i+4000][:4000])
for m in re.findall(r"f_bsnsAncm_downloadAtchFile\('([^']*)','([^']*)','([^']*)'",t): print('ATTACH',m[0],m[1],m[2])
PY
  ;;
known)
  shift; for i in "$@"; do grep -qx "$i" "$KNOWN" || echo "$i" >> "$KNOWN"; done; echo "known +$#";;
publish)
  cd "$REPO" || exit 1
  git pull -q origin main || { echo "PULL_FAIL"; exit 1; }
  python3 -I - "$TODAY" "$2" "$3" "$4" "${5:-}" "$REPO" "$W/all-list.json" <<'PY'
import json,glob,sys,os
today,checked,note,newc,d,repo,src=sys.argv[1:8]
p=os.path.join(repo,'data.json')
data=json.load(open(p,encoding='utf-8'))
if d:
    ns=[]
    for f in glob.glob(d+'/*.json'):
        x=json.load(open(f,encoding='utf-8')); ns.append(x.get('data',x))
    data['notices']=sorted(ns,key=lambda x:x['addedAt'],reverse=True)[:10]
data['meta']={"lastRun":today,"newCount":int(newc),"checked":checked,"note":note}
json.dump(data,open(p,'w',encoding='utf-8'),ensure_ascii=False,indent=2)
# 전체 공고 목록(all.json): 리포트에 있는 공고는 관련있음, 나머지는 관련없음
if os.path.exists(src):
    rel={x['ancmId'] for x in data['notices']}
    items=json.load(open(src,encoding='utf-8'))
    for x in items: x['related']=x['ancmId'] in rel
    items.sort(key=lambda x:(not x['related'], x['deadline'] or '9999'))
    json.dump({"checkedOn":today,"items":items},open(os.path.join(repo,'all.json'),'w',encoding='utf-8'),ensure_ascii=False,indent=2)
PY
  git add data.json all.json tools/known.txt
  git diff --cached --quiet && { echo "NO_CHANGE"; exit 0; }
  git -c user.name=saetu0422 -c user.email=junsoi0422@gmail.com commit -qm "Update data.json $TODAY

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>
Claude-Session: https://claude.ai/code/session_01NP6ysfLfG2oqVaZXfJcTU5" && git push origin main 2>&1 | tail -1;;
*) echo "usage: daily.sh check|detail|known|publish"; exit 2;;
esac
