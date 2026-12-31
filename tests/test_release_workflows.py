import json
import os
import pathlib
import re
import shutil
import subprocess
import tempfile
import unittest

import yaml

ROOT = pathlib.Path(__file__).resolve().parents[1]
EXPRESSION = re.compile(r'\$\{\{\s*(.*?)\s*\}\}')


class ReleaseWorkflowsTest(unittest.TestCase):
    def test_tags_use_the_commit_that_passed_the_build(self):
        workflow = yaml.safe_load((ROOT / '.github/workflows/create-version-tag.yml').read_text())
        checkout = next(step for step in workflow['jobs']['create-tag']['steps']
                        if step.get('uses', '').startswith('actions/checkout@'))
        self.assertEqual(checkout['with'].get('ref'), '${{ github.event.workflow_run.head_sha }}',
                         'A newer default-branch commit must not be tagged using an older build result')

    def test_tags_only_trusted_default_branch_builds(self):
        workflow = yaml.safe_load((ROOT / '.github/workflows/create-version-tag.yml').read_text())
        condition = workflow['jobs']['create-tag']['if']
        self.assertIn("github.event.workflow_run.event != 'pull_request'", condition,
                      'A fork pull request from a branch named main must not reach the tagging job')
        self.assertIn('github.event.workflow_run.head_repository.full_name == github.repository', condition,
                      'Only builds of this repository may move the release tags')


class CreateVersionTagStepsTest(unittest.TestCase):
    def setUp(self):
        workdir = tempfile.TemporaryDirectory()
        self.addCleanup(workdir.cleanup)
        self.workdir = pathlib.Path(workdir.name)
        self.env = {
            **os.environ,
            'GIT_CONFIG_GLOBAL': os.devnull,
            'GIT_CONFIG_NOSYSTEM': '1',
            'GIT_AUTHOR_NAME': 'Release Test',
            'GIT_AUTHOR_EMAIL': 'release-test@example.com',
            'GIT_COMMITTER_NAME': 'Release Test',
            'GIT_COMMITTER_EMAIL': 'release-test@example.com',
        }
        self.origin = self.workdir / 'origin.git'
        self.maintainer = self.workdir / 'maintainer'
        self.release_2_1_0, self.release_2_2_0 = self.publish_releases()

    def git(self, cwd, *args):
        result = subprocess.run(['git', *args], cwd=cwd, env=self.env, capture_output=True, text=True)
        if result.returncode != 0:
            self.fail(f'git {" ".join(args)} failed: {result.stderr.strip()}')
        return result.stdout.strip()

    def commit_release(self, version):
        (self.maintainer / 'release.json').write_text(json.dumps({'version': version}))
        self.git(self.maintainer, 'add', '-A')
        self.git(self.maintainer, 'commit', '-qm', f'Release {version}')
        return self.git(self.maintainer, 'rev-parse', 'HEAD')

    def publish_releases(self):
        self.git(self.workdir, 'init', '-q', '--bare', '-b', 'main', str(self.origin))
        self.git(self.workdir, 'clone', '-q', str(self.origin), str(self.maintainer))
        # Releases made before the helper existed have commits without it.
        release_2_1_0 = self.commit_release('2.1.0')
        (self.maintainer / 'scripts').mkdir()
        shutil.copy(ROOT / 'scripts/update-moving-tags.sh', self.maintainer / 'scripts')
        release_2_2_0 = self.commit_release('2.2.0')
        self.git(self.maintainer, 'push', '-q', 'origin', 'main')
        self.publish_tags(release_2_1_0, 'v2.1.0')
        return release_2_1_0, release_2_2_0

    def publish_tags(self, commit, *tags):
        for tag in tags:
            self.git(self.maintainer, 'tag', '-f', '-a', tag, '-m', tag, commit)
            self.git(self.maintainer, 'push', '-q', '--force', 'origin', f'refs/tags/{tag}')

    def published_commit(self, tag):
        return self.git(self.origin, 'rev-parse', f'{tag}^{{commit}}')

    def run_tag_steps(self, commit, version, tag_exists, step_names):
        workflow = yaml.safe_load((ROOT / '.github/workflows/create-version-tag.yml').read_text())
        steps = {step.get('name'): step for step in workflow['jobs']['create-tag']['steps']}
        expressions = {
            'steps.version.outputs.version': version,
            'steps.check-tag.outputs.exists': tag_exists,
            'steps.major.outputs.major': version.split('.')[0],
            'github.workflow_sha': self.release_2_2_0,
        }

        def resolve(text):
            return EXPRESSION.sub(lambda match: expressions[match.group(1)], str(text))

        runner = self.workdir / 'runner'
        runner_temp = self.workdir / 'runner-temp'
        summary = self.workdir / 'summary.md'
        runner_temp.mkdir()
        self.git(self.workdir, 'clone', '-q', str(self.origin), str(runner))
        self.git(runner, 'checkout', '-q', '--detach', commit)
        for name in step_names:
            step = steps[name]
            env = {
                **self.env,
                'RUNNER_TEMP': str(runner_temp),
                'GITHUB_STEP_SUMMARY': str(summary),
                **{key: resolve(value) for key, value in step.get('env', {}).items()},
            }
            result = subprocess.run(['bash', '--noprofile', '--norc', '-eo', 'pipefail', '-c', resolve(step['run'])],
                                    cwd=runner, env=env, capture_output=True, text=True)
            if result.returncode != 0:
                self.fail(f'"{name}" exited with status {result.returncode}: {result.stderr.strip()}')
        return summary.read_text()

    def test_rerun_of_build_without_helper_keeps_newer_release(self):
        self.publish_tags(self.release_2_2_0, 'v2.2.0', 'latest', 'v2')

        summary = self.run_tag_steps(self.release_2_1_0, '2.1.0', 'true',
                                     ['Configure git', 'Update moving tags', 'Summary'])

        for tag in ('latest', 'v2'):
            self.assertEqual(self.published_commit(tag), self.release_2_2_0,
                             f'A rerun of the 2.1.0 build must not move {tag} back')
            self.assertIn(f'| {tag} | {self.release_2_2_0[:7]} (newer release, unchanged) |', summary)

    def test_rerun_of_build_leaves_missing_tag_missing_and_reports_it(self):
        self.publish_tags(self.release_2_2_0, 'v2.2.0', 'v2')

        summary = self.run_tag_steps(self.release_2_1_0, '2.1.0', 'true',
                                     ['Configure git', 'Update moving tags', 'Summary'])

        self.assertEqual(self.git(self.origin, 'tag', '--list', 'latest'), '',
                         'A rerun of the 2.1.0 build must not recreate latest behind 2.2.0')
        self.assertEqual(self.published_commit('v2'), self.release_2_2_0)
        self.assertIn('| latest | (missing; newer release already tagged) |', summary)

    def test_release_moves_both_tags_and_reports_them(self):
        self.publish_tags(self.release_2_1_0, 'latest', 'v2')

        summary = self.run_tag_steps(self.release_2_2_0, '2.2.0', 'false',
                                     ['Configure git', 'Create and push version tag', 'Update moving tags', 'Summary'])

        for tag in ('v2.2.0', 'latest', 'v2'):
            self.assertEqual(self.published_commit(tag), self.release_2_2_0)
        for tag in ('latest', 'v2'):
            self.assertIn(f'| {tag} | v2.2.0 |', summary)


class UpdateWorkflowStepsTest(unittest.TestCase):
    def test_pull_request_is_named_after_the_packaged_version(self):
        workflow = yaml.safe_load((ROOT / '.github/workflows/update-claude-code.yml').read_text())
        steps = workflow['jobs']['check-and-update']['steps']
        update = next(step for step in steps if step.get('id') == 'update')
        pull_request = next(step for step in steps if step.get('id') == 'create-pr')
        workdir = tempfile.TemporaryDirectory()
        self.addCleanup(workdir.cleanup)
        repository = pathlib.Path(workdir.name)
        (repository / 'release.json').write_text('{"version": "2.1.0"}\n')
        (repository / 'scripts').mkdir()
        # Stands in for the release channel moving to 2.2.0 after the check step ran.
        (repository / 'scripts/update-version.sh').write_text(
            '#!/usr/bin/env bash\necho \'{"version": "2.2.0"}\' > release.json\n')
        (repository / 'scripts/update-version.sh').chmod(0o755)
        outputs = repository / 'outputs'

        result = subprocess.run(['bash', '--noprofile', '--norc', '-eo', 'pipefail', '-c', update['run']],
                                cwd=repository, env={**os.environ, 'GITHUB_OUTPUT': str(outputs)},
                                capture_output=True, text=True)

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(outputs.read_text(), 'version=2.2.0\n')
        for field in ('title', 'commit-message', 'branch'):
            self.assertTrue(pull_request['with'][field].endswith('${{ steps.update.outputs.version }}'),
                            f'The pull request {field} must name the packaged version')

    def summarize(self, **step_results):
        workflow = yaml.safe_load((ROOT / '.github/workflows/update-claude-code.yml').read_text())
        summary = next(step for step in workflow['jobs']['check-and-update']['steps']
                       if step.get('name') == 'Summary')
        self.assertEqual(set(step_results), set(summary['env']) - {'CURRENT_VERSION'})
        workdir = tempfile.TemporaryDirectory()
        self.addCleanup(workdir.cleanup)
        report = pathlib.Path(workdir.name) / 'summary.md'
        subprocess.run(['bash', '--noprofile', '--norc', '-eo', 'pipefail', '-c', summary['run']], check=True,
                       env={**os.environ, 'GITHUB_STEP_SUMMARY': str(report), 'CURRENT_VERSION': '2.1.0',
                            **step_results})
        return report.read_text()

    def test_summary_reports_the_pull_request_only_when_one_was_created(self):
        created = self.summarize(PACKAGED_VERSION='2.2.0', PULL_REQUEST_NUMBER='7', JOB_STATUS='success')
        self.assertIn('- **Latest Version:** 2.2.0', created)
        self.assertIn('Pull request created', created)

        # The check step could not read the release channel, and the update step
        # then found the packaged version on it.
        unchanged = self.summarize(PACKAGED_VERSION='2.1.0', PULL_REQUEST_NUMBER='', JOB_STATUS='success')
        self.assertIn('Already up to date', unchanged)
        self.assertNotIn('Pull request created', unchanged)

        # Packaging succeeded and a later step failed, with or without a pull request.
        for pull_request_number in ('', '7'):
            failed = self.summarize(PACKAGED_VERSION='2.2.0', PULL_REQUEST_NUMBER=pull_request_number,
                                    JOB_STATUS='failure')
            self.assertIn('The run did not complete', failed)
            self.assertNotIn('Already up to date', failed)
            self.assertNotIn('Pull request created', failed)


# Records each call, lists the alarm issues, and keeps the body of a created issue.
GH_STAND_IN = '''#!/usr/bin/env python3
import json
import os
import sys

arguments = sys.argv[1:]
with open(os.environ['GH_CALLS'], 'a') as calls:
    calls.write(json.dumps(arguments) + '\\n')
if arguments[:2] == ['issue', 'list']:
    with open(os.environ['GH_ISSUES']) as issues_file:
        issues = json.load(issues_file)
    if arguments[arguments.index('--state') + 1] == 'open':
        issues = [issue for issue in issues if issue['state'] == 'OPEN']
    print(json.dumps(issues))
elif arguments[0] == 'api':
    with open(os.environ['GH_ISSUE_BODY'], 'w') as body:
        body.write(sys.stdin.read())
'''


class ReleaseFreshnessWorkflowStepsTest(unittest.TestCase):
    STALL = {
        'RELEASED_VERSION': '2.1.337',
        'AWAITED_VERSION': '2.1.340',
        'AWAITED_PUBLISHED_AT': '2026-12-08T22:05:51Z',
        'AWAITED_RELEASE_URL': 'https://github.com/anthropics/claude-code/releases/tag/v2.1.340',
        'GRACE_HOURS': '3',
    }
    STALL_TITLE = 'Release tags stopped at Claude Code 2.1.337, behind 2.1.340'
    EARLIER_STALL_TITLE = 'Release tags stopped at Claude Code 2.1.337, behind 2.1.339'

    def run_step(self, name, issues, **step_env):
        workflow = yaml.safe_load((ROOT / '.github/workflows/check-release-freshness.yml').read_text())
        job = workflow['jobs']['check']
        step = next(step for step in job['steps'] if step.get('name') == name)
        self.assertEqual(set(step_env), set(step['env']))
        workdir = tempfile.TemporaryDirectory()
        self.addCleanup(workdir.cleanup)
        workdir = pathlib.Path(workdir.name)
        calls, body = workdir / 'gh-calls', workdir / 'issue-body.md'
        (workdir / 'issues.json').write_text(json.dumps(issues))
        calls.touch()
        body.touch()
        gh = workdir / 'bin/gh'
        gh.parent.mkdir()
        gh.write_text(GH_STAND_IN)
        gh.chmod(0o755)

        result = subprocess.run(['bash', '--noprofile', '--norc', '-eo', 'pipefail', '-c', step['run']],
                                capture_output=True, text=True,
                                env={**os.environ, 'PATH': f'{gh.parent}{os.pathsep}{os.environ["PATH"]}',
                                     'GH_CALLS': str(calls), 'GH_ISSUES': str(workdir / 'issues.json'),
                                     'GH_ISSUE_BODY': str(body), 'ALARM_LABEL': job['env']['ALARM_LABEL'],
                                     'GITHUB_SERVER_URL': 'https://github.com',
                                     'GITHUB_REPOSITORY': 'example/claude-code-nix',
                                     'GITHUB_REPOSITORY_OWNER': 'example', **step_env})

        self.assertEqual(result.returncode, 0, result.stderr)
        return [json.loads(call) for call in calls.read_text().splitlines()], body.read_text()

    def created_issues(self, issues):
        calls, body = self.run_step('Open the alarm issue', issues, **self.STALL)
        return [call for call in calls if call[:2] == ['api', 'repos/example/claude-code-nix/issues']], body

    def closed_alarm(self, title, reason):
        return {'title': title, 'state': 'CLOSED', 'stateReason': reason}

    def test_stall_opens_an_issue_assigned_to_the_repository_owner(self):
        (created,), body = self.created_issues([])

        fields = dict(field.split('=', 1) for flag, field in zip(created, created[1:]) if flag in ('-f', '-F'))
        self.assertEqual(fields, {'title': self.STALL_TITLE, 'labels[]': 'release-alarm',
                                  'assignees[]': 'example', 'body': '@-'})
        self.assertIn('`v2.1.337`', body)
        self.assertIn('[Claude Code v2.1.340](https://github.com/anthropics/claude-code/releases/tag/v2.1.340)', body)
        self.assertIn('`2026-12-08T22:05:51Z` (UTC), more than 3 hours before', body)
        linked_workflows = re.findall(r'https://github\.com/example/claude-code-nix/actions/workflows/([\w.-]+)\)',
                                      body)
        self.assertEqual(len(linked_workflows), 4)
        for workflow_file in linked_workflows:
            self.assertTrue((ROOT / '.github/workflows' / workflow_file).is_file(),
                            f'The alarm issue links to {workflow_file}, which does not exist')

    def test_stall_with_an_open_alarm_opens_no_second_issue(self):
        # Upstream moved from 2.1.339 to 2.1.340 while the first alarm was still open.
        created, _ = self.created_issues([{'title': self.EARLIER_STALL_TITLE, 'state': 'OPEN', 'stateReason': ''}])

        self.assertEqual(created, [])

    def test_alarm_closed_as_not_planned_acknowledges_only_its_own_gap(self):
        acknowledged, _ = self.created_issues([self.closed_alarm(self.STALL_TITLE, 'NOT_PLANNED')])
        self.assertEqual(acknowledged, [])

        wider_gap, _ = self.created_issues([self.closed_alarm(self.EARLIER_STALL_TITLE, 'NOT_PLANNED')])
        self.assertEqual(len(wider_gap), 1, 'A gap that grew after the acknowledgement must raise a new alarm')

    def test_gap_that_returns_after_a_recovery_raises_a_new_alarm(self):
        created, _ = self.created_issues([self.closed_alarm(self.STALL_TITLE, 'COMPLETED')])

        self.assertEqual(len(created), 1)

    def test_fresh_tags_close_the_open_alarm(self):
        calls, _ = self.run_step('Close the alarm issue',
                                 [{'number': 7, 'state': 'OPEN'}, {'number': 5, 'state': 'CLOSED'}],
                                 RELEASED_VERSION='2.1.345', GRACE_HOURS='3')

        (closed,) = [call for call in calls if call[:2] == ['issue', 'close']]
        options = dict(zip(closed[3::2], closed[4::2]))
        self.assertEqual(closed[2], '7')
        # The reason separates a recovery from an acknowledgement when the same gap returns.
        self.assertEqual(options['--reason'], 'completed')
        self.assertIn('`v2.1.345`', options['--comment'])
        self.assertIn('more than 3 hours', options['--comment'])

    def test_fresh_tags_without_an_alarm_change_nothing(self):
        calls, _ = self.run_step('Close the alarm issue', [{'number': 5, 'state': 'CLOSED'}],
                                 RELEASED_VERSION='2.1.345', GRACE_HOURS='3')

        self.assertEqual([call[:2] for call in calls], [['issue', 'list']])


if __name__ == '__main__':
    unittest.main()
