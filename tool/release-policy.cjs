const builds = ['android.yml','windows.yml','macos.yml'];
function trusted(run, repository, sha) {
  return run.head_sha === sha && run.head_branch === 'main' && run.head_repository?.full_name === repository && ['push','workflow_dispatch'].includes(run.event);
}
function publishedAndroid(release, version, abi, bundle) {
  if (!bundle) return false;
  const signed = bundle.artifact.name.endsWith('-release');
  const mode = signed ? 'release' : 'development-release';
  const suffix = signed ? '' : '-development';
  const assets = new Set(release.assets.map(asset => asset.name));
  return [
    `auralis-${version}-android-${abi}-${mode}.apk`,
    `auralis-${version}-android-${abi}${suffix}-provenance.zip`,
    `SHA256SUMS-android-${abi}${suffix}.txt`,
  ].every(name => assets.has(name));
}

async function resolve(github, context, {allowAndroidOnly = false, includeMacos = false, testedCommit} = {}) {
  const {owner, repo} = context.repo;
  const repository = `${owner}/${repo}`;
  const trigger = context.payload.workflow_run;
  if (testedCommit && !/^[a-f0-9]{40}$/.test(testedCommit)) {
    throw new Error('Enter the full 40-character tested commit SHA.');
  }
  const sha = trigger?.head_sha ?? (testedCommit || context.sha);
  if (!/^[a-f0-9]{40}$/.test(sha) ||
      (trigger && (!trusted(trigger, repository, sha) || trigger.conclusion !== 'success'))) {
    return {ready: false};
  }
  const compare = await github.request('GET /repos/{owner}/{repo}/compare/{basehead}', {
    owner, repo, basehead: `${sha}...main`,
  });
  if (!['ahead', 'identical'].includes(compare.data.status)) {
    throw new Error('Build commit is not on main');
  }
  const {data: manifest} = await github.rest.repos.getContent({
    owner, repo, ref: sha, path: 'pubspec.yaml',
  });
  const version = Buffer.from(manifest.content, 'base64').toString('utf8')
    .match(/^version:\s*((?:0|[1-9]\d*)\.(?:0|[1-9]\d*)\.(?:0|[1-9]\d*))\+\d+\s*$/m)?.[1];
  if (!version) throw new Error('Build commit needs a stable pubspec version');
  const tag = `v${version}`;
  let release;
  try {
    ({data: release} = await github.rest.repos.getReleaseByTag({owner, repo, tag}));
  } catch (error) {
    if (error.status !== 404) throw error;
  }
  if (release?.prerelease) throw new Error(`${tag} is already a prerelease`);
  const stable = release?.draft === false;
  // A rerun can use the older publisher YAML with the current main policy.
  if (stable && !allowAndroidOnly) {
    return {ready: false, head_sha: sha, reason: `${tag} is already stable.`};
  }

  let android, x64, windows, macos;
  for (const workflow_id of builds) {
    // The Windows bundle has already been published for a stable release.
    if (stable && workflow_id === 'windows.yml') continue;
    if (workflow_id === 'macos.yml' && !includeMacos) continue;
    // GitHub's status filter can omit completed runs still returned by head_sha.
    let runs;
    try {
      runs = await github.paginate(github.rest.actions.listWorkflowRuns, {
        owner, repo, workflow_id, head_sha: sha, per_page: 100,
      });
    } catch (error) {
      if (workflow_id === 'macos.yml' && error.status === 404) continue;
      throw error;
    }
    const matching = runs.filter(r => trusted(r, repository, sha) && r.status === 'completed' && r.conclusion === 'success')
      .sort((a, b) => b.id - a.id);
    for (const run of matching) {
      let artifacts;
      try {
        artifacts = await github.paginate(github.rest.actions.listWorkflowRunArtifacts, {
          owner, repo, run_id: run.id, per_page: 100,
        });
      } catch (error) {
        if (error.status === 404) continue;
        throw error;
      }
      const available = artifacts.filter(a => !a.expired);
      if (workflow_id === 'windows.yml') {
        const artifact = available.find(a => a.name === 'auralis-windows-x64');
        if (artifact) {
          windows = {run, artifact};
          break;
        }
      } else if (workflow_id === 'macos.yml') {
        const artifact = available.find(a => a.name === 'auralis-macos-arm64');
        if (artifact) {
          macos = {run, artifact};
          break;
        }
      } else {
        const arm64 = available.find(a => /^auralis-android-arm64-v8a-(release|development)$/.test(a.name));
        const optional = available.find(a => /^auralis-android-x86_64-(release|development)$/.test(a.name));
        if (arm64 && !android) android = {run, artifact: arm64};
        if (optional && !x64) x64 = {run, artifact: optional};
        if (android && x64) break;
      }
    }
  }

  if (!stable && (!android || !windows)) {
    const missing = [!android && 'Android arm64', !windows && 'Windows x64'].filter(Boolean).join(' and ');
    return {ready: false, head_sha: sha, reason: `Missing successful, unexpired ${missing} build artifacts for ${tag} at ${sha}.`};
  }
  let macosSkipReason = '';
  if (stable) {
    if (publishedAndroid(release, version, 'arm64-v8a', android)) android = undefined;
    if (publishedAndroid(release, version, 'x86_64', x64)) x64 = undefined;
    if (['macos-universal.pkg', 'SHA256SUMS-macos-arm64.txt'].every(
      name => release.assets.some(asset => asset.name === name),
    )) macos = undefined;
    if (macos) {
      const {data: taggedCommit} = await github.rest.repos.getCommit({owner, repo, ref: tag});
      if (taggedCommit.sha !== sha) {
        macos = undefined;
        macosSkipReason = `${tag} points to ${taggedCommit.sha}, but the macOS installer was built at ${sha}. Use a new app version for a different commit.`;
      }
    }
    if (!android && !x64 && !macos) {
      return {
        ready: false,
        alreadyStable: true,
        head_sha: sha,
        reason: macosSkipReason || `${tag} is already stable. No additional platform bundles are available to publish.`,
      };
    }
  }
  const receipt = `published-${sha}-${android?.run.id ?? 0}-${windows?.run.id ?? 0}${x64 ? '-' + x64.run.id : ''}${macos ? '-macos-' + macos.run.id : ''}`;
  return {
    ready: true,
    head_sha: sha,
    windows_run: windows?.run.id ?? '',
    windows_artifact_id: windows?.artifact.id ?? '',
    macos_run: macos?.run.id ?? '',
    macos_artifact_id: macos?.artifact.id ?? '',
    macos_skip_reason: macosSkipReason,
    android_run: android?.run.id ?? '',
    android_artifact: android?.artifact.name ?? '',
    android_artifact_id: android?.artifact.id ?? '',
    signed: android?.artifact.name.endsWith('-release') ?? false,
    x64_run: x64?.run.id ?? '',
    x64_artifact: x64?.artifact.name ?? '',
    x64_artifact_id: x64?.artifact.id ?? '',
    x64_signed: x64?.artifact.name.endsWith('-release') ?? false,
    receipt,
  };
}
function cleanupCandidates(runs, currentRun, now=Date.now(), publishedBuilds=new Set(), publishedCommits=new Set()) {
  const failures=new Set(['failure','timed_out','startup_failure','action_required']);
  const lastPublisherFailure = runs.reduce((latest, run) =>
    run.path === '.github/workflows/publish-release.yml' && run.head_branch === 'main' &&
    run.status === 'completed' && failures.has(run.conclusion) ? Math.max(latest, run.id) : latest, 0);
  const expired=r=>r.status==='completed' && failures.has(r.conclusion) && Number.isFinite(Date.parse(r.updated_at)) && now-Date.parse(r.updated_at)>=600000;
  const isBuild=r=>builds.some(f=>r.path===`.github/workflows/${f}`);
  const latest=new Map();
  for(const r of runs.filter(isBuild)) {
    const key=`${r.head_sha}:${r.path}`,old=latest.get(key);
    if(!old || r.id>old.id || (r.id===old.id && (r.run_attempt??1)>(old.run_attempt??1))) latest.set(key,r);
  }
  const abandoned=new Set();
  for(const r of latest.values()) {
    if(expired(r) && [...latest.values()].filter(other=>other.head_sha===r.head_sha).every(other=>other.status==='completed')) abandoned.add(r.head_sha);
  }
  return runs.filter(r=>r.id!==currentRun && r.id!==lastPublisherFailure && r.status==='completed' && (
    r.conclusion==='skipped' || (r.conclusion==='success' && (!isBuild(r) || r.head_branch !== 'main' || !['push','workflow_dispatch'].includes(r.event) || publishedBuilds.has(r.id) || publishedCommits.has(r.head_sha) || abandoned.has(r.head_sha))) || expired(r)
  )).map(r=>r.id);
}
module.exports={resolve,cleanupCandidates,trusted};
