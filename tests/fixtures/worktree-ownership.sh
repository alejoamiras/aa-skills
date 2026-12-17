# shellcheck shell=bash disable=SC2154  # MR, GB, AW, GC and the helpers come from the smoke that sources this
# Sourced by tests/smoke-agent-worktree.sh inside its --merged fixture: whose branch or commit it is (written here,
# merged in, copied, recreated, made detached) decides what done --merged deletes or keeps.
both_have() { git -C "$MR" show-ref --verify --quiet "refs/heads/$1" && on_origin "$1"; }
env -C "$MR" "$AW" new ps --no-start >/dev/null 2>&1 && git -C "$MR" checkout -q -b ps-alice && echo a > "$MR/ps-alice.txt"
git -C "$MR" add ps-alice.txt && "${GC[@]}" -C "$MR" commit -qm alice && git -C "$MR" checkout -q main && git -C "$MR" push -q origin ps-alice
git -C "$(wt ps)" merge -q --ff-only ps-alice && git -C "$(wt ps)" branch -q -c worktree-ps ps-keep && work ps ps.txt
git -C "$(wt ps)" push -q origin worktree-ps && merge_pr 79 ps-alice && merge_pr 80 worktree-ps
t "branches between HEAD and the trunk that this worktree did not write: done exit 0" "$AW" 'done' ps --merged
t "...a clone's branch merged in survives here and on origin" both_have ps-alice
t "...and a copy of worktree-<slug> survives" has_branch ps-keep
env -C "$MR" "$AW" new cr --no-start >/dev/null 2>&1 && git -C "$MR" branch -q cr-release main && git -C "$MR" push -q origin cr-release
git -C "$(wt cr)" checkout -q cr-release
t "a shared branch checked out with no commit here: done exit 0" "$AW" 'done' cr --merged
t "...it survives here and on origin" both_have cr-release
env -C "$MR" "$AW" new rp --no-start >/dev/null 2>&1 && git -C "$(wt rp)" checkout -q -b rp-topic && work rp rp.txt && git -C "$(wt rp)" push -q origin rp-topic
git -C "$(wt rp)" checkout -q worktree-rp && git -C "$MR" branch -q -f rp-topic main && git -C "$MR" push -q -f origin rp-topic
git -C "$(wt rp)" checkout -q rp-topic
t "a written branch repointed since and checked out again: done exit 0" "$AW" 'done' rp --merged
t "...it survives here and on origin" both_have rp-topic
env -C "$MR" "$AW" new fx --no-start >/dev/null 2>&1 && git -C "$(wt fx)" checkout -q --detach && work fx fx.txt && echo more >> "$(wt fx)/fx.txt"
"${GC[@]}" -C "$(wt fx)" commit -qam "fixup! fx.txt" && git -C "$(wt fx)" switch -q -c fx-feat
GIT_SEQUENCE_EDITOR=true "${GC[@]}" -C "$(wt fx)" rebase -q -i --autosquash main && git -C "$(wt fx)" push -q origin fx-feat
merge_pr 81 fx-feat && git -C "$(wt fx)" switch -q worktree-fx
t "a detached commit and its fixup, a branch started on them, autosquashed and merged: done exit 0" "$AW" 'done' fx --merged
env -C "$MR" "$AW" new ry --no-start >/dev/null 2>&1 && git -C "$MR" checkout -q -b ry-source && for f in ry-one ry-two; do
  echo "$f" > "$MR/$f.txt" && git -C "$MR" add "$f.txt" && "${GC[@]}" -C "$MR" commit -qm "$f"; done
git -C "$MR" checkout -q main && bump ry && git -C "$(wt ry)" switch -q --detach ry-source && "${GC[@]}" -C "$(wt ry)" rebase -q --merge main
RY=$(git -C "$(wt ry)" rev-parse HEAD) && git -C "$(wt ry)" switch -q --detach HEAD^ && git -C "$(wt ry)" switch -q -c ry-replay "$RY"
bump ry && "${GC[@]}" -C "$(wt ry)" rebase -q --merge main && git -C "$MR" merge -q --ff-only ry-replay && git -C "$MR" push -q origin main
git -C "$(wt ry)" switch -q --detach main
refused "a detached rebase's interior commit, its tip branched and rebased again, refuses" "would drop the last ref" "$AW" 'done' ry --merged
env -C "$MR" "$AW" new rq --no-start >/dev/null 2>&1 && work rq rq1.txt && git -C "$(wt rq)" branch -q rq-keep && bump rq
"${GC[@]}" -C "$(wt rq)" rebase -q main && git -C "$MR" merge -q --ff-only worktree-rq && git -C "$MR" push -q origin main
git -C "$(wt rq)" checkout -q -b rq-done main && git -C "$MR" branch -q -D worktree-rq && git -C "$MR" branch -q --no-track worktree-rq main
git -C "$MR" push -q origin worktree-rq
t "worktree-<slug> rebased and landed, then recreated: done exit 0" "$AW" 'done' rq --merged
t "...the recreated branch survives here and on origin" both_have worktree-rq
env -C "$MR" "$AW" new rh --no-start >/dev/null 2>&1 && work rh rh1.txt && work rh rh2.txt && bump rh && "${GC[@]}" -C "$(wt rh)" rebase -q --merge main
git -C "$(wt rh)" switch -q --detach && git -C "$(wt rh)" reset -q --hard HEAD^ && git -C "$(wt rh)" switch -q worktree-rh && git -C "$(wt rh)" reset -q --hard main
t "a detached reset inside a rebased branch, then a branch reset: done exit 0" "$AW" 'done' rh --merged
env -C "$MR" "$AW" new tp --no-start >/dev/null 2>&1 && git -C "$(wt tp)" switch -q -c tp-topic && work tp tp.txt && git -C "$(wt tp)" push -q -u origin tp-topic
merge_pr 82 tp-topic && git -C "$(wt tp)" push -q origin :tp-topic && git -C "$(wt tp)" switch -q worktree-tp && git -C "$(wt tp)" branch -q -D tp-topic
git -C "$(wt tp)" branch -q tp-topic main
t "a merged branch deleted, then its name recreated: done exit 0" "$AW" 'done' tp --merged
env -C "$MR" "$AW" new ia --no-start >/dev/null 2>&1 && work ia ia1.txt && bump ia && "${GC[@]}" -C "$(wt ia)" rebase -q main
git -C "$(wt ia)" push -q origin worktree-ia && merge_pr 83 worktree-ia && git -C "$(wt ia)" checkout -q -b ia-arc2 main && work ia ia2.txt
git -C "$(wt ia)" push -q origin ia-arc2 && merge_pr 84 ia-arc2 && git -C "$(wt ia)" branch -q -D worktree-ia
t "the first arc rebased on worktree-<slug>, merged and deleted, a second merged: done exit 0" "$AW" 'done' ia --merged
env -C "$MR" "$AW" new hv --no-start >/dev/null 2>&1 && work hv hv1.txt && git -C "$(wt hv)" checkout -q -b hv-feat && work hv hv2.txt
git -C "$(wt hv)" push -q origin hv-feat && merge_pr 85 hv-feat && git -C "$(wt hv)" checkout -q worktree-hv
t "HEAD inside the head of a branch's merged PR proven after it: done exit 0" "$AW" 'done' hv --merged
env -C "$MR" "$AW" new hc --no-start >/dev/null 2>&1 && git -C "$(wt hc)" branch -q -c worktree-hc hc-copy && git -C "$(wt hc)" checkout -q hc-copy
work hc hc.txt && git -C "$(wt hc)" push -q origin hc-copy && merge_pr 86 hc-copy
git -C "$(wt hc)" checkout -q worktree-hc && git -C "$(wt hc)" merge -q --ff-only hc-copy
t "worktree-<slug> fast-forwarded to a merged copy: done exit 0" "$AW" 'done' hc --merged
env -C "$MR" "$AW" new pm --no-start >/dev/null 2>&1 && git -C "$MR" checkout -q -b pm-base && echo b > "$MR/pm-base.txt"
git -C "$MR" add pm-base.txt && "${GC[@]}" -C "$MR" commit -qm pm-base && PM=$(git -C "$MR" rev-parse HEAD) && git -C "$MR" checkout -q main && bump pm
git -C "$(wt pm)" checkout -q -b pm-side "$PM" && "${GC[@]}" -C "$(wt pm)" pull -q --no-rebase --no-edit "file://$GB" main
git -C "$(wt pm)" push -q origin pm-side && merge_pr 87 pm-side && git -C "$(wt pm)" checkout -q worktree-pm
t "a branch whose one commit here is a merge pulled from a URL: done exit 0" "$AW" 'done' pm --merged
tn "...it goes, as this worktree's" has_branch pm-side
env -C "$MR" "$AW" new ni --no-start >/dev/null 2>&1 && work ni ni.txt && GIT_SEQUENCE_EDITOR=true "${GC[@]}" -C "$(wt ni)" rebase -q -i main
git -C "$(wt ni)" push -q origin worktree-ni && merge_pr 88 worktree-ni
t "an interactive rebase that changed nothing: done exit 0" "$AW" 'done' ni --merged
tn "...worktree-<slug> still goes" has_branch worktree-ni
env -C "$MR" "$AW" new pq --no-start >/dev/null 2>&1 && git -C "$MR" checkout -q -b pq-source && for f in pq-a pq-b; do
  echo "$f" > "$MR/$f.txt" && git -C "$MR" add "$f.txt" && "${GC[@]}" -C "$MR" commit -qm "$f"; done
git -C "$MR" checkout -q main && bump pq && git -C "$(wt pq)" switch -q --detach pq-source
"${GC[@]}" -C "$(wt pq)" pull -q --rebase "file://$GB" main && PQI=$(git -C "$(wt pq)" rev-parse HEAD^) && PQT=$(git -C "$(wt pq)" rev-parse HEAD)
git -C "$(wt pq)" switch -q --detach "$PQI" && git -C "$(wt pq)" switch -q -c pq-second "$PQT" && bump pq
"${GC[@]}" -C "$(wt pq)" rebase -q main && git -C "$MR" merge -q --ff-only pq-second && git -C "$MR" push -q origin main
git -C "$(wt pq)" switch -q --detach main
refused "a detached pull --rebase's interior commit, its tip branched and rebased again, refuses" "would drop the last ref" "$AW" 'done' pq --merged
env -C "$MR" "$AW" new nq --no-start >/dev/null 2>&1 && work nq nq1.txt && GIT_SEQUENCE_EDITOR=true "${GC[@]}" -C "$(wt nq)" rebase -q -i main
git -C "$MR" merge -q --ff-only worktree-nq && git -C "$(wt nq)" switch -q -c nq-second main && bump nq
git -C "$MR" branch -q -D worktree-nq && git -C "$MR" branch -q --no-track worktree-nq main && git -C "$MR" push -q origin worktree-nq
t "worktree-<slug> after a no-op interactive rebase, landed, then recreated: done exit 0" "$AW" 'done' nq --merged
t "...the recreated branch survives here and on origin" both_have worktree-nq
env -C "$MR" "$AW" new rv --no-start >/dev/null 2>&1 && git -C "$(wt rv)" switch -q -c rv-side && work rv rv.txt && git -C "$(wt rv)" push -q origin rv-side
git -C "$MR" merge -q --ff-only rv-side && git -C "$MR" push -q origin main && git -C "$(wt rv)" switch -q worktree-rv
git -C "$MR" branch -q -m rv-side rv-kept && git -C "$MR" push -q origin rv-kept
t "a written branch renamed since: done exit 0" "$AW" 'done' rv --merged
t "...it survives under its new name here and on origin" both_have rv-kept
env -C "$MR" "$AW" new lc --no-start >/dev/null 2>&1 && work lc lc1.txt && bump lc && "${GC[@]}" -C "$(wt lc)" rebase -q main
git -C "$(wt lc)" push -q origin worktree-lc && merge_pr 89 worktree-lc && git -C "$(wt lc)" switch -q -c lc-second main && work lc lc2.txt
git -C "$(wt lc)" push -q origin lc-second && merge_pr 90 lc-second && git -C "$MR" branch -q -D worktree-lc
git -C "$MR" branch -q --no-track worktree-lc main && git -C "$MR" push -q -f origin worktree-lc
t "worktree-<slug> rebased, merged and recreated, a second arc merged: done exit 0" "$AW" 'done' lc --merged
env -C "$MR" "$AW" new vv --no-start >/dev/null 2>&1 && work vv vv1.txt && work vv vv2.txt && bump vv && "${GC[@]}" -C "$(wt vv)" rebase -q main
VV=$(git -C "$(wt vv)" rev-parse HEAD^) && git -C "$(wt vv)" switch -q --detach "$VV" && git -C "$(wt vv)" switch -q worktree-vv
git -C "$(wt vv)" reset -q --hard main && git -C "$(wt vv)" switch -q --detach "$VV" && git -C "$(wt vv)" switch -q worktree-vv
t "a rebased interior commit visited, its branch reset, then visited again: done exit 0" "$AW" 'done' vv --merged
env -C "$MR" "$AW" new uc --no-start >/dev/null 2>&1 && work uc uc1.txt && git -C "$(wt uc)" switch -q -c uc-second && work uc uc2.txt
git -C "$(wt uc)" push -q origin uc-second && merge_pr 91 uc-second && git -C "$(wt uc)" reset -q --hard main && git -C "$(wt uc)" switch -q worktree-uc
t "HEAD inside an upper's merged PR, the upper reset to the trunk since: done exit 0" "$AW" 'done' uc --merged
env -C "$MR" "$AW" new ud --no-start >/dev/null 2>&1 && work ud ud1.txt && git -C "$(wt ud)" switch -q -c ud-second && work ud ud2.txt
git -C "$(wt ud)" push -q origin ud-second && merge_pr 92 ud-second && git -C "$(wt ud)" switch -q worktree-ud
git -C "$(wt ud)" push -q origin :ud-second && git -C "$(wt ud)" branch -q -D ud-second
t "HEAD inside an upper's merged PR, the upper deleted since: done exit 0" "$AW" 'done' ud --merged
env -C "$MR" "$AW" new vo --no-start >/dev/null 2>&1 && git -C "$(wt vo)" switch -q -c vo-side && work vo vo.txt && VO=$(git -C "$(wt vo)" rev-parse HEAD)
git -C "$(wt vo)" switch -q --detach HEAD && git -C "$(wt vo)" switch -q vo-side && git -C "$(wt vo)" switch -q worktree-vo && git -C "$MR" branch -q -D vo-side
git -C "$(wt vo)" switch -q --detach "$VO" && git -C "$(wt vo)" switch -q worktree-vo && git -C "$(wt vo)" switch -q --detach main
refused "a commit made on a branch deleted since, visited from that branch earlier, refuses" "would drop the last ref" "$AW" 'done' vo --merged
ln -s "$GB" "$S/origin(copy).git" && env -C "$MR" "$AW" new pp --no-start >/dev/null 2>&1 && git -C "$MR" checkout -q -b pp-source && for f in pp-a pp-b; do
  echo "$f" > "$MR/$f.txt" && git -C "$MR" add "$f.txt" && "${GC[@]}" -C "$MR" commit -qm "$f"; done
git -C "$MR" checkout -q main && bump pp && git -C "$(wt pp)" switch -q --detach pp-source
"${GC[@]}" -C "$(wt pp)" pull -q --rebase "file://$S/origin(copy).git" main && PPI=$(git -C "$(wt pp)" rev-parse HEAD^) && PPT=$(git -C "$(wt pp)" rev-parse HEAD)
git -C "$(wt pp)" switch -q --detach "$PPI" && git -C "$(wt pp)" switch -q -c pp-second "$PPT" && bump pp
"${GC[@]}" -C "$(wt pp)" rebase -q main && git -C "$MR" merge -q --ff-only pp-second && git -C "$MR" push -q origin main
git -C "$(wt pp)" switch -q --detach main
refused "...the same from a pull URL holding parentheses, refuses" "would drop the last ref" "$AW" 'done' pp --merged
env -C "$MR" "$AW" new rz --no-start >/dev/null 2>&1 && work rz rz1.txt && bump rz && "${GC[@]}" -C "$(wt rz)" rebase -q main
git -C "$MR" merge -q --ff-only worktree-rz && git -C "$(wt rz)" switch -q -c rz-second main && bump rz
git -C "$MR" branch -q -m worktree-rz rz-kept && git -C "$MR" branch -q worktree-rz main && git -C "$MR" push -q origin rz-kept worktree-rz
t "worktree-<slug> rebased, renamed away and recreated: done exit 0" "$AW" 'done' rz --merged
t "...the recreated branch survives here and on origin" both_have worktree-rz
t "...and so does the renamed one" both_have rz-kept
env -C "$MR" "$AW" new hx --no-start >/dev/null 2>&1 && work hx hx1.txt && work hx hx2.txt && HX=$(git -C "$(wt hx)" rev-parse HEAD^)
git -C "$(wt hx)" push -q origin worktree-hx && merge_pr 93 worktree-hx && git -C "$(wt hx)" reset -q --hard main && git -C "$(wt hx)" switch -q --detach "$HX"
t "detached at a squash-merged interior commit, its branch reset to the trunk: done exit 0" "$AW" 'done' hx --merged
env -C "$MR" "$AW" new up --no-start >/dev/null 2>&1 && work up up1.txt && git -C "$(wt up)" switch -q -c up-topic && work up up2.txt
git -C "$(wt up)" push -q origin up-topic && merge_pr 94 up-topic && git -C "$(wt up)" reset -q --hard main && work up up3.txt
git -C "$(wt up)" push -q -f origin up-topic && merge_pr 95 up-topic && git -C "$(wt up)" switch -q worktree-up
t "HEAD inside the first of two merged PRs from one upper name: done exit 0" "$AW" 'done' up --merged
env -C "$MR" "$AW" new ta --no-start >/dev/null 2>&1 && git -C "$(wt ta)" switch -q -c ta-topic && work ta ta1.txt && bump ta
"${GC[@]}" -C "$(wt ta)" rebase -q main && git -C "$(wt ta)" switch -q --detach HEAD && git -C "$(wt ta)" switch -q ta-topic
git -C "$(wt ta)" switch -q worktree-ta && git -C "$(wt ta)" branch -q -D ta-topic
refused "a rebased branch, looked at detached, then deleted unmerged, refuses" "would drop the last ref" "$AW" 'done' ta --merged
env -C "$MR" "$AW" new mr --no-start >/dev/null 2>&1 && work mr mr.txt && git -C "$(wt mr)" push -q origin worktree-mr
merge_pr 96 worktree-mr && git -C "$(wt mr)" branch -q -m mr-renamed
t "worktree-<slug> merged, then renamed while checked out: done exit 0" "$AW" 'done' mr --merged
env -C "$MR" "$AW" new nf --no-start >/dev/null 2>&1 && git -C "$(wt nf)" switch -q -c nf-old && work nf nf1.txt && git -C "$(wt nf)" branch -q -m nf-old nf-new
bump nf && "${GC[@]}" -C "$(wt nf)" rebase -q main && git -C "$(wt nf)" push -q origin nf-new && merge_pr 97 nf-new
git -C "$(wt nf)" switch -q worktree-nf && git -C "$(wt nf)" branch -q -D nf-new
t "a branch renamed while checked out, rebased, merged and deleted: done exit 0" "$AW" 'done' nf --merged
env -C "$MR" "$AW" new ng --no-start >/dev/null 2>&1 && git -C "$(wt ng)" switch -q -c ng-old && work ng ng1.txt && bump ng
"${GC[@]}" -C "$(wt ng)" rebase -q main && git -C "$(wt ng)" branch -q -m ng-old ng-new && git -C "$(wt ng)" push -q origin ng-new && merge_pr 98 ng-new
git -C "$(wt ng)" push -q origin :ng-new && git -C "$(wt ng)" fetch -q --prune origin
git -C "$(wt ng)" switch -q worktree-ng && git -C "$(wt ng)" branch -q -D ng-new
t "...the same with the rename after the rebase: done exit 0" "$AW" 'done' ng --merged
env -C "$MR" "$AW" new cb --no-start >/dev/null 2>&1 && git -C "$(wt cb)" switch -q --detach && work cb cb1.txt && work cb cb2.txt
CB=$(git -C "$(wt cb)" rev-parse HEAD) && git -C "$(wt cb)" switch -q --detach HEAD^ && git -C "$(wt cb)" switch -q --detach "$CB"
git -C "$(wt cb)" switch -q -c cb-topic && bump cb && "${GC[@]}" -C "$(wt cb)" rebase -q main
git -C "$MR" merge -q --ff-only cb-topic && git -C "$MR" push -q origin main
t "detached commits, a look back, a branch started on the tip, rebased and landed: done exit 0" "$AW" 'done' cb --merged
env -C "$MR" "$AW" new nx --no-start >/dev/null 2>&1 && git -C "$(wt nx)" switch -q -c nx-topic && work nx nx1.txt && work nx nx2.txt && bump nx
"${GC[@]}" -C "$(wt nx)" rebase -q main && git -C "$(wt nx)" switch -q --detach HEAD^ && git -C "$(wt nx)" switch -q -c nx-temp
GIT_SEQUENCE_EDITOR=: "${GC[@]}" -C "$(wt nx)" rebase -q -i main && git -C "$(wt nx)" switch -q nx-topic && git -C "$(wt nx)" branch -q -D nx-temp
git -C "$(wt nx)" reset -q --hard main
t "a no-op interactive rebase on a branch made at an interior commit, deleted, then a reset: done exit 0" "$AW" 'done' nx --merged
env -C "$MR" "$AW" new hy --no-start >/dev/null 2>&1 && git -C "$(wt hy)" switch -q -c hy-topic && work hy hy1.txt && work hy hy2.txt && bump hy
"${GC[@]}" -C "$(wt hy)" rebase -q main && git -C "$(wt hy)" switch -q --detach && git -C "$(wt hy)" reset -q --hard HEAD^
git -C "$(wt hy)" switch -q hy-topic && git -C "$(wt hy)" branch -q -m "$(printf 'abc%.0s' $(seq 13))a" 2>/dev/null && git -C "$(wt hy)" reset -q --hard main
t "a branch later renamed to a hex-looking name: done exit 0" "$AW" 'done' hy --merged
env -C "$MR" "$AW" new al --no-start >/dev/null 2>&1 && git -C "$(wt al)" switch -q -c al-topic && work al al-topic.txt
git -C "$(wt al)" switch -q -c al-old worktree-al && work al al-wip.txt && git -C "$(wt al)" switch -q worktree-al && git -C "$(wt al)" switch -q al-old
"${GC[@]}" -C "$MR" commit -q --allow-empty -m al-advance && "${GC[@]}" -C "$(wt al)" rebase -q --merge main al-topic
git -C "$(wt al)" branch -q -D al-old && git -C "$(wt al)" branch -q -m al-old
git -C "$MR" merge -q --ff-only al-old && git -C "$MR" push -q origin main
refused "a branch rebased by name, then renamed to a name deleted just before, refuses for the old branch's commit" "would drop the last ref" "$AW" 'done' al --merged
env -C "$MR" "$AW" new fq --no-start >/dev/null 2>&1 && work fq fq1.txt && work fq fq2.txt
"${GC[@]}" -C "$MR" commit -q --allow-empty -m fq-advance && git -C "$MR" push -q origin main && "${GC[@]}" -C "$(wt fq)" rebase -q --merge main
git -C "$(wt fq)" switch -q --detach HEAD^ && FQ=$(git -C "$(wt fq)" rev-parse HEAD) && git -C "$(wt fq)" switch -q -c fq-temp main
"${GC[@]}" -C "$(wt fq)" rebase -q --merge "$FQ" && git -C "$(wt fq)" switch -q worktree-fq && git -C "$(wt fq)" branch -q -D fq-temp
git -C "$(wt fq)" reset -q --hard main
t "a fast-forwarding rebase onto a rebased interior commit, its branch deleted, then a reset: done exit 0" "$AW" 'done' fq --merged
env -C "$MR" "$AW" new ls --no-start >/dev/null 2>&1 && git -C "$(wt ls)" switch -q -c ls-topic && work ls ls-wip.txt && git -C "$(wt ls)" branch -q -m ls-parked
git -C "$MR" switch -q -c ls-topic && echo t > "$MR/ls-target.txt" && git -C "$MR" add ls-target.txt && "${GC[@]}" -C "$MR" commit -qm ls-target
git -C "$MR" switch -q main && "${GC[@]}" -C "$MR" commit -q --allow-empty -m ls-advance && "${GC[@]}" -C "$(wt ls)" rebase -q --merge main ls-topic
git -C "$(wt ls)" branch -q -D ls-parked && git -C "$MR" merge -q --ff-only ls-topic && git -C "$MR" push -q origin main
refused "the checked-out branch renamed away, a new one under its old name rebased from it, the renamed one deleted, refuses" "would drop the last ref" "$AW" 'done' ls --merged
env -C "$MR" "$AW" new tz --no-start >/dev/null 2>&1 && work tz tz-wip.txt && git -C "$(wt tz)" branch -q -m tz-topic && git -C "$(wt tz)" branch -q -m tz-parked
git -C "$MR" switch -q -c worktree-tz && echo t > "$MR/tz-target.txt" && git -C "$MR" add tz-target.txt && "${GC[@]}" -C "$MR" commit -qm tz-target
git -C "$MR" switch -q main && "${GC[@]}" -C "$MR" commit -q --allow-empty -m tz-advance && "${GC[@]}" -C "$(wt tz)" rebase -q --merge main worktree-tz
git -C "$(wt tz)" branch -q -D tz-parked && git -C "$MR" merge -q --ff-only worktree-tz && git -C "$MR" push -q origin main
refused "...the same rebasing a third name HEAD was on before both renames, refuses" "would drop the last ref" "$AW" 'done' tz --merged
env -C "$MR" "$AW" new lr --no-start >/dev/null 2>&1 && git -C "$(wt lr)" checkout -q -b lr-topic && work lr lr.txt && git -C "$(wt lr)" checkout -q worktree-lr
git -C "$MR" branch -q -f lr-topic main && work lr lr2.txt
LR=$("$AW" 'done' lr --merged 2>&1) && echo "FAIL  ...lr unexpectedly succeeded"
t "a refusal reports no branch as left alone" bash -c 'case "$1" in *"left alone"*) exit 1 ;; *"not proven merged"*) exit 0 ;; *) exit 1 ;; esac' _ "$LR"
t "--help prints the whole header" bash -c '"$1" --help | grep -q "an authenticated gh"' _ "$AW"
