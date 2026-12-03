"""Copy the checked cards into the repo's cards/ folder under their public names and note those names.

usage: python3 pipeline/stage_cards.py --post out/post.json --dest cards-repo/cards [--prefix draft-]
"""
import argparse
import json
import pathlib
import shutil

ap = argparse.ArgumentParser()
ap.add_argument('--post', required=True)
ap.add_argument('--dest', required=True)
ap.add_argument('--prefix', default='')
a = ap.parse_args()

post_path = pathlib.Path(a.post)
post = json.loads(post_path.read_text())
dest = pathlib.Path(a.dest)
dest.mkdir(parents=True, exist_ok=True)
names = []
for i, card in enumerate(post['cards'], 1):
    name = f"{a.prefix}{post['day']}-{i}.jpg"
    shutil.copyfile(card, dest / name)
    names.append(f'cards/{name}')
post['files'] = names
post_path.write_text(json.dumps(post, ensure_ascii=False, indent=1))
print('staged', ', '.join(names))
