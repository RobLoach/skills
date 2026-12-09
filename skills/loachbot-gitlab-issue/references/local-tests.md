<!-- SHARED: local-tests -->
# Running tests locally

The placeholders are `SKILL.md`'s.

- **DDEV** (`ddev` on `PATH`): in the worktree, `ddev config --project-type=drupal --docroot=web --project-name="<project>-$(basename <worktree-path>)" && ddev add-on get ddev/ddev-drupal-contrib && ddev start && ddev poser && ddev symlink-project`, then `ddev phpunit`, `ddev phpcs`, `ddev phpstan` or `ddev eslint` mirror the CI jobs.
- **Without DDEV**, unit tests need nothing more. Kernel and functional tests need a database, and Drupal 11 refuses SQLite older than 3.45; check PHP's own with `php -r 'echo (new PDO("sqlite::memory:"))->query("select sqlite_version()")->fetchColumn();'`. Older, use a container: `docker run -d --rm --name "loachbot-db-$(basename <worktree-path>)" -p 3306:3306 -e MARIADB_ROOT_PASSWORD=root -e MARIADB_DATABASE=db mariadb:lts` with `SIMPLETEST_DB=mysql://root:root@127.0.0.1/db`.
- Never commit the harness: add `.ddev/`, `web/`, `vendor/` and `composer.contrib.*` to `$(git rev-parse --git-common-dir)/info/exclude`, which every worktree shares, so they never show up as untracked.

## Tearing it down

`git worktree remove` deletes the files and nothing else: the DDEV project stays registered with its containers running, and the database container keeps its port. Before the worktree goes, however the run ends:

```bash
# Whichever of the two this run started. -O skips the snapshot: the site was a throwaway.
ddev delete -Oy "<project>-$(basename <worktree-path>)"
docker stop "loachbot-db-$(basename <worktree-path>)"
```
<!-- /SHARED: local-tests -->
