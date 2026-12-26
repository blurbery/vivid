#!/usr/bin/env python3
"""Prepare one local Vivid branch for a combined PR, or verify its exact head.

Run in a full Vivid checkout with Git 2.38+ and authenticated GitHub CLI.
No checkout, push, PR edit, merge into main or release. See docs/release/versioning.md.
"""
import argparse
import json
import os
import re
import subprocess
import sys

REPO = "blurbery/vivid"
URL = f"https://github.com/{REPO}.git"


def git(*args):
    return subprocess.check_output(["git", *args], text=True).strip()


def snapshot(numbers):
    # Read every selected PR and main together. Only integers enter the query.
    fields = """
      state isDraft baseRefName headRefName headRefOid title
      headRepository { nameWithOwner }
      author { login }
      reviewDecision
      reviewThreads(first: 100) { nodes { isResolved } pageInfo { hasNextPage } }
    """
    pulls = "\n".join(f"pr{n}: pullRequest(number: {n}) {{ {fields} }}" for n in numbers)
    query = """query { repository(owner: "blurbery", name: "vivid") {
      ref(qualifiedName: "refs/heads/main") { target { oid } }
    """ + pulls + "} }"
    result = subprocess.check_output(["gh", "api", "--hostname", "github.com",
                                      "graphql", "-f", f"query={query}"], text=True)
    repo = json.loads(result)["data"]["repository"]
    return repo["ref"]["target"]["oid"], {n: repo[f"pr{n}"] for n in numbers}


def check_member(number, pr):
    if (not pr or pr["state"] != "OPEN" or pr["isDraft"] or pr["baseRefName"] != "main"
            or (pr["author"] or {}).get("login") != "blurbery"
            or (pr["headRepository"] or {}).get("nameWithOwner") != REPO
            or not pr["headRefName"].startswith("ci/round/")):
        raise ValueError(f"#{number} must be an open, ready Vivid owner PR from ci/round/ into main.")
    threads = pr["reviewThreads"]
    if (pr["reviewDecision"] == "CHANGES_REQUESTED" or threads["pageInfo"]["hasNextPage"]
            or any(not t["isResolved"] for t in threads["nodes"])):
        raise ValueError(f"#{number} has outstanding or unverified reviews.")


def commit(tree, parents, message):
    args = [arg for parent in parents for arg in ("-p", parent)]
    # Inherited GIT_AUTHOR_* and GIT_COMMITTER_* override user.name and user.email.
    env = os.environ.copy()
    for role in ("AUTHOR", "COMMITTER"):
        env[f"GIT_{role}_NAME"] = "blurbery"
        env[f"GIT_{role}_EMAIL"] = "271863866+blurbery@users.noreply.github.com"
    return subprocess.check_output(["git", "commit-tree", tree, *args, "-m", message],
                                   env=env, text=True).strip()


def combine(base, members):
    # Temporary two-parent commits retain merge ancestry for overlapping PRs.
    # Only the final single-parent snapshot will be on the branch.
    tip = base
    base_tree = tree = git("rev-parse", f"{base}^{{tree}}")
    for number, pr in members.items():
        head = pr["headRefOid"]
        result = subprocess.run(["git", "merge-tree", "--write-tree", tip, head],
                                stdout=subprocess.PIPE, text=True)
        if result.returncode:
            raise ValueError(f"Cannot combine #{number}. Resolve conflicts on the source branch "
                             f"and try again.\n{result.stdout}")
        merged = result.stdout.strip()
        if merged == tree:
            raise ValueError(f"#{number} adds nothing to the round. Check for duplicate or stacked changes.")
        tree = merged
        tip = commit(tree, [tip, head], f"Combine #{number}")
    if tree == base_tree:
        raise ValueError("The complete round leaves main unchanged.")
    return tree


def message_for(members):
    # The squash title determines the release. Keep each member's exact revision
    # in the commit body, without copying arbitrary PR text into Git history.
    titles = [pr["title"] for pr in members.values() if "[skip release]" not in pr["title"].lower()]
    if not titles:
        prefix = "chore"
    elif any(re.match(r"^[a-z]+(?:\([^)]*\))?!:", title) for title in titles):
        prefix = "feat!"
    elif any(re.match(r"^feat(?:\([^)]*\))?:", title) for title in titles):
        prefix = "feat"
    else:
        prefix = "fix"
    subject = f"{prefix}: combine " + ", ".join(f"#{n}" for n in members)
    if not titles:
        subject += " [skip release]"
    return subject + "\n\n" + "\n".join(f"Round-PR: #{n} {pr['headRefOid']}" for n, pr in members.items())


def prepare(numbers, verify=None):
    if not numbers or min(numbers) < 1 or len(set(numbers)) != len(numbers):
        raise ValueError("Supply distinct positive PR numbers in merge order.")
    if verify is not None and not re.fullmatch(r"[0-9a-f]{40}", verify):
        raise ValueError("Use the full combined PR head SHA.")
    base, members = snapshot(numbers)
    for number, pr in members.items():
        check_member(number, pr)
    # Fetch immutable objects only. No checkout or update to tracking branches.
    revisions = [base] + [pr["headRefOid"] for pr in members.values()]
    if verify:
        revisions.append(verify)
    git("fetch", "--no-tags", "--no-write-fetch-head", "--no-recurse-submodules", URL, *revisions)
    message = message_for(members)
    tree = combine(base, members)
    if snapshot(numbers) != (base, members):
        raise ValueError("Main or a selected PR changed during preparation. Try again.")
    if verify:
        if (git("show", "-s", "--format=%P", verify) != base
                or git("show", "-s", "--format=%T", verify) != tree
                or git("show", "-s", "--format=%B", verify) != message):
            raise ValueError("The combined head no longer matches main and the selected PRs. Rebuild it.")
        print(f"Verified {verify} against main {base} and the selected PRs.")
        return
    head = commit(tree, [base], message)
    branch = f"ci/combined-{head[:12]}"
    git("branch", "--no-track", branch, head)
    print(f"Local branch {branch} at {head} on main {base}\n{message}")
    print("Review the diff, write a descriptive PR title and collect the release bullets before publishing.")
    print("If this round already has an open combined PR, push this commit to that PR's branch; don't open another.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("numbers", type=int, nargs="+", help="selected round PRs in merge order")
    parser.add_argument("--verify", metavar="SHA", help="check the combined head instead of creating a branch")
    args = parser.parse_args()
    try:
        prepare(args.numbers, args.verify)
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))
