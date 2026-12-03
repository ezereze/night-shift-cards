"""Post the day's checked card(s) to the Instagram Story through Buffer's API, in order.

usage: BUFFER_API_KEY=... python3 pipeline/post_story.py --post out/post.json --repo OWNER/REPO --sha COMMIT
                                                          --channel BUFFER_CHANNEL_ID [--draft]
The cards must already be pushed (stage_cards.py, then git push): Buffer takes images only by public URL.
--draft saves them in Buffer as drafts instead of posting (for a test).
"""
import argparse
import json
import os
import sys
import time
import urllib.error
import urllib.request

API = 'https://api.buffer.com'
MUTATION = """mutation CreatePost($input: CreatePostInput!) {
  createPost(input: $input) {
    __typename
    ... on PostActionSuccess { post { id status } }
    ... on MutationError { message }
  }
}"""


def wait_public(url):
    for _ in range(10):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, method='HEAD'), timeout=20) as r:
                if r.status == 200 and r.headers.get('Content-Type', '').startswith('image/'):
                    return True
        except urllib.error.URLError:
            pass
        time.sleep(3)
    return False


def create_post(key, variables):
    body = json.dumps({'query': MUTATION, 'variables': variables}).encode()
    req = urllib.request.Request(API, data=body, headers={'Content-Type': 'application/json',
                                                          'Authorization': f'Bearer {key}'})
    with urllib.request.urlopen(req, timeout=60) as r:
        return json.loads(r.read())


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--post', required=True)
    ap.add_argument('--repo', required=True)
    ap.add_argument('--sha', required=True)
    ap.add_argument('--channel', required=True)
    ap.add_argument('--draft', action='store_true')
    a = ap.parse_args()
    key = os.environ.get('BUFFER_API_KEY', '')
    if not key:
        print('BUFFER_API_KEY is not set', file=sys.stderr)
        return 1
    post = json.load(open(a.post))
    for name in post['files']:
        url = f'https://raw.githubusercontent.com/{a.repo}/{a.sha}/{name}'
        if not wait_public(url):
            print(f'{name}: not reachable at its public link, nothing posted', file=sys.stderr)
            return 1
        variables = {'input': {
            'channelId': a.channel,
            'schedulingType': 'automatic',
            'mode': 'shareNow',
            'metadata': {'instagram': {'type': 'story', 'shouldShareToFeed': False}},
            'assets': [{'image': {'url': url, 'metadata': {'altText': post['summary']}}}],
        }}
        if a.draft:
            variables['input']['saveToDraft'] = True
        res = create_post(key, variables)
        got = (res.get('data') or {}).get('createPost') or {}
        if res.get('errors') or got.get('__typename') != 'PostActionSuccess':
            msg = got.get('message') or '; '.join(e.get('message', '') for e in res.get('errors', []))
            print(f'{name}: Buffer refused it: {msg}', file=sys.stderr)
            return 1
        print(f"{name}: {'saved as a draft' if a.draft else 'posted'} (Buffer post {got['post']['id']}, {got['post']['status']})")
        time.sleep(5)          # keeps multi-card days in order
    return 0


if __name__ == '__main__':
    sys.exit(main())
