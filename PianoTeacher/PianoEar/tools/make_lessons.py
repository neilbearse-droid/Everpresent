import json, os, sys
OUT = sys.argv[1]
N = {'C2':36,'G2':43,'A2':45,'B2':47,'C3':48,'D3':50,'E3':52,'F3':53,'G3':55,'A3':57,'B3':59,
     'C4':60,'D4':62,'E4':64,'F4':65,'G4':67,'A4':69,'B4':71,'C5':72}
RH_FINGER = {'C4':1,'D4':2,'E4':3,'F4':4,'G4':5}
LH_FINGER = {'C3':5,'D3':4,'E3':3,'F3':2,'G3':1}

def events(seq, hand, fingers=None):
    """seq: list of (note-or-'R', duration)."""
    beat, out = 0.0, []
    for note, dur in seq:
        if note == 'R':
            out.append({'beat': beat, 'duration': dur, 'notes': [], 'hand': hand})
        else:
            e = {'beat': beat, 'duration': dur, 'notes': [N[note]], 'hand': hand}
            if fingers and note in fingers: e['fingers'] = [fingers[note]]
            out.append(e)
        beat += dur
    return out

def lesson(id, order, title, summary, seq, hand, tempo=80, ts=(4,4), fingers=None):
    return {'id': id, 'order': order, 'title': title, 'summary': summary, 'tempo': tempo,
            'timeSignature': list(ts), 'keySignature': 0, 'hands': hand,
            'events': events(seq, hand, fingers)}

q, h, w, e, dq, dh = 1, 2, 4, 0.5, 1.5, 3
L = []
L.append(lesson('01-middle-c', 1, 'Hello, Middle C', 'Find middle C and play it with your thumb.',
    [('C4',q),('C4',q),('C4',q),('C4',q), ('C4',h),('C4',h), ('C4',q),('C4',q),('C4',h), ('C4',w)],
    'right', fingers=RH_FINGER))
L.append(lesson('02-c-d-e', 2, 'C, D, E', 'Three white keys, three fingers.',
    [('C4',q),('D4',q),('E4',h), ('E4',q),('D4',q),('C4',h), ('C4',q),('D4',q),('E4',q),('D4',q), ('C4',w)],
    'right', fingers=RH_FINGER))
L.append(lesson('03-five-finger-walk', 3, 'Five-Finger Walk', 'Climb up to G and back down to C.',
    [('C4',q),('D4',q),('E4',q),('F4',q), ('G4',w), ('G4',q),('F4',q),('E4',q),('D4',q), ('C4',w)],
    'right', fingers=RH_FINGER))
L.append(lesson('04-hot-cross-buns', 4, 'Hot Cross Buns', 'A traditional tune with quick eighth notes.',
    [('E4',q),('D4',q),('C4',h), ('E4',q),('D4',q),('C4',h),
     ('C4',e),('C4',e),('C4',e),('C4',e),('D4',e),('D4',e),('D4',e),('D4',e), ('E4',q),('D4',q),('C4',h)],
    'right', tempo=90, fingers=RH_FINGER))
L.append(lesson('05-left-hand-hello', 5, 'Left Hand Says Hello', 'Your left hand plays in the bass clef. Pinkie on C.',
    [('C3',q),('D3',q),('E3',q),('F3',q), ('G3',h),('R',h), ('G3',q),('F3',q),('E3',q),('D3',q), ('C3',w)],
    'left', fingers=LH_FINGER))
L.append(lesson('06-ode-to-joy', 6, 'Ode to Joy', "Beethoven's famous tune, right hand.",
    [('E4',q),('E4',q),('F4',q),('G4',q), ('G4',q),('F4',q),('E4',q),('D4',q),
     ('C4',q),('C4',q),('D4',q),('E4',q), ('E4',dq),('D4',e),('D4',h),
     ('E4',q),('E4',q),('F4',q),('G4',q), ('G4',q),('F4',q),('E4',q),('D4',q),
     ('C4',q),('C4',q),('D4',q),('E4',q), ('D4',dq),('C4',e),('C4',h)],
    'right', tempo=100, fingers=RH_FINGER))
L.append(lesson('07-waltz-in-three', 7, 'Waltz in Three', 'Count 1-2-3. Some notes last a long time.',
    [('C4',q),('E4',q),('G4',q), ('G4',dh), ('F4',q),('E4',q),('D4',q), ('C4',dh)],
    'right', tempo=90, ts=(3,4), fingers=RH_FINGER))
# ---- Phase 3: intervals, chords, hands together ----------------------------
# A part is a list of (notes, duration[, fingers]); notes is a note name, a
# list of names (an interval or chord, sounded together), or 'R' for a rest.
def part(hand, items):
    beat, out = 0.0, []
    for item in items:
        notes, dur = item[0], item[1]
        fingers = item[2] if len(item) > 2 else None
        if notes == 'R':
            out.append({'beat': beat, 'duration': dur, 'notes': [], 'hand': hand})
        else:
            names = notes if isinstance(notes, list) else [notes]
            e = {'beat': beat, 'duration': dur, 'notes': [N[n] for n in names], 'hand': hand}
            if fingers is not None:
                e['fingers'] = fingers if isinstance(fingers, list) else [fingers]
            out.append(e)
        beat += dur
    return out

def multi(id, order, title, summary, parts, hands, tempo=80, ts=(4,4)):
    events = sorted((e for p in parts for e in p), key=lambda e: (e['beat'], e['hand'] != 'left'))
    return {'id': id, 'order': order, 'title': title, 'summary': summary, 'tempo': tempo,
            'timeSignature': list(ts), 'keySignature': 0, 'hands': hands, 'events': events}

N.update({'A4': 69, 'F2': 41, 'D2': 38, 'E2': 40})

# 8. Take turns: the hands alternate, never together until the last bar.
L.append(multi('08-take-turns', 8, 'Take Turns', 'Right hand, then left hand, then both at the very end.', [
    part('right', [('C4',q,1),('D4',q,2),('E4',q,3),('R',q), ('R',w), ('E4',q,3),('F4',q,4),('G4',q,5),('R',q), ('R',w), ('E4',w,3)]),
    part('left',  [('R',w), ('G3',q,1),('F3',q,2),('E3',q,3),('R',q), ('R',w), ('E3',q,3),('D3',q,4),('C3',q,5),('R',q), ('C3',w,5)]),
], 'both'))

# 9. Harmonic thirds in the right hand.
L.append(multi('09-thirds', 9, 'Thirds', 'Two keys at once, with one key skipped between them.', [
    part('right', [(['C4','E4'],h,[1,3]),(['D4','F4'],h,[2,4]), (['E4','G4'],w,[3,5]),
                   (['D4','F4'],h,[2,4]),(['C4','E4'],h,[1,3]), (['D4','F4'],q,[2,4]),(['E4','G4'],q,[3,5]),(['C4','E4'],h,[1,3])]),
], 'right'))

# 10. The C major chord, right hand.
L.append(multi('10-c-major-chord', 10, 'Your First Chord', 'C major: thumb, middle finger and pinkie together.', [
    part('right', [(['C4','E4','G4'],h,[1,3,5]),(['C4','E4','G4'],h,[1,3,5]),
                   ('C4',q,1),('E4',q,3),('G4',h,5),
                   (['C4','E4','G4'],q,[1,3,5]),(['C4','E4','G4'],q,[1,3,5]),(['C4','E4','G4'],h,[1,3,5]),
                   (['C4','E4','G4'],w,[1,3,5])]),
], 'right'))

# 11. Left-hand chords: C, F (over C) and G (over B).
L.append(multi('11-left-hand-chords', 11, 'Left Hand Chords', 'Three chords that fit lots of songs.', [
    part('left', [(['C3','E3','G3'],w,[5,3,1]), (['C3','F3','A3'],w,[5,2,1]), (['B2','D3','G3'],w,[5,3,1]), (['C3','E3','G3'],w,[5,3,1])]),
], 'left'))

# 12. Ode to Joy with a left hand (the right hand is lesson 6's melody).
L.append(multi('12-ode-to-joy-together', 12, 'Ode to Joy, Hands Together', 'The tune you know, with chords underneath.', [
    part('right', [('E4',q,3),('E4',q,3),('F4',q,4),('G4',q,5), ('G4',q,5),('F4',q,4),('E4',q,3),('D4',q,2),
                   ('C4',q,1),('C4',q,1),('D4',q,2),('E4',q,3), ('E4',dq,3),('D4',e,2),('D4',h,2),
                   ('E4',q,3),('E4',q,3),('F4',q,4),('G4',q,5), ('G4',q,5),('F4',q,4),('E4',q,3),('D4',q,2),
                   ('C4',q,1),('C4',q,1),('D4',q,2),('E4',q,3), ('D4',dq,2),('C4',e,1),('C4',h,1)]),
    # Bar 7 leaves C3 out of the left hand: an octave struck by both hands
    # at the same instant is the ear's weakest case (see README).
    part('left', [(['C3','E3','G3'],w,[5,3,1]), (['B2','D3','G3'],w,[5,3,1]), (['C3','E3','G3'],w,[5,3,1]), (['B2','D3','G3'],w,[5,3,1]),
                  (['C3','E3','G3'],w,[5,3,1]), (['B2','D3','G3'],w,[5,3,1]), (['E3','G3'],w,[3,1]), (['B2','D3','G3'],h,[5,3,1]), (['E3','G3'],h,[3,1])]),
], 'both', tempo=90))

# 13. Twinkle, Twinkle (traditional), hands together.
L.append(multi('13-twinkle-together', 13, 'Twinkle, Twinkle', 'A traditional tune, with a walking left hand.', [
    part('right', [('C4',q,1),('C4',q,1),('G4',q,4),('G4',q,4), ('A4',q,5),('A4',q,5),('G4',h,4),
                   ('F4',q,3),('F4',q,3),('E4',q,2),('E4',q,2), ('D4',q,2),('D4',q,2),('C4',h,1)]),
    part('left', [('C3',w,5), ('F3',h,2),('E3',h,3), ('D3',h,4),('C3',h,5), ('G3',h,1),('C3',h,5)]),
], 'both', tempo=90))

# ---- Phase 4: the rest of the starter curriculum (14-30) -------------------
# Every note name from C2 to C7, with sharps (F#4) and flats (Bb4).
_PC = {'C':0,'D':2,'E':4,'F':5,'G':7,'A':9,'B':11}
for _oct in range(2, 8):
    for _l, _v in _PC.items():
        _m = 12 * (_oct + 1) + _v
        N[f'{_l}{_oct}'] = _m
        N[f'{_l}#{_oct}'] = _m + 1
        N[f'{_l}b{_oct}'] = _m - 1

def keyed(lesson, key):
    lesson['keySignature'] = key
    return lesson

RH_G = {'G4':1,'A4':2,'B4':3,'C5':4,'D5':5}
RH_F = {'F4':1,'G4':2,'A4':3,'Bb4':4,'C5':5}
RH_FS = {'F#4':1,'G4':2,'A4':3,'B4':4}
LH_MID = {'C4':1,'B3':2,'A3':3,'G3':4,'F3':5}
def f(fingers, name): return fingers.get(name)
def rh(seq, fingers=RH_FINGER):
    return part('right', [(n, d, f(fingers, n)) if n != 'R' and f(fingers, n) else (n, d) for n, d in seq])
def lh(seq, fingers=LH_FINGER):
    return part('left', [(n, d, f(fingers, n)) if n != 'R' and f(fingers, n) else (n, d) for n, d in seq])

# 14. Find every C: the C just left of the two black keys, in three places.
L.append(multi('14-find-every-c', 14, 'Find Every C', 'C sits just left of the two black keys. Find three of them.', [
    rh([('C4',w), ('R',w), ('C5',w), ('C4',h),('R',h), ('C5',w)]),
    lh([('R',w), ('C3',w), ('R',w), ('R',h),('C3',h), ('R',w)]),
], 'both'))

# 15. Steps (next key) and skips (one key missed out).
L.append(lesson('15-steps-and-skips', 15, 'Steps and Skips', 'A step goes to the next key; a skip jumps over one.',
    [('C4',q),('D4',q),('E4',q),('C4',q), ('E4',q),('F4',q),('G4',h),
     ('G4',q),('E4',q),('F4',q),('D4',q), ('E4',q),('D4',q),('C4',h)], 'right', fingers=RH_FINGER))

# 16. The left hand walks the whole C position.
L.append(lesson('16-left-hand-walk', 16, 'Left Hand Walk', 'All five left-hand fingers, up and back.',
    [('C3',q),('D3',q),('E3',q),('F3',q), ('G3',q),('F3',q),('E3',q),('D3',q),
     ('C3',q),('E3',q),('G3',q),('E3',q), ('C3',w)], 'left', fingers=LH_FINGER))

# 17. Mary Had a Little Lamb (traditional; Lowell Mason's 1830s tune).
L.append(lesson('17-mary-had-a-little-lamb', 17, 'Mary Had a Little Lamb', 'A traditional song with lots of repeated notes.',
    [('E4',q),('D4',q),('C4',q),('D4',q), ('E4',q),('E4',q),('E4',h), ('D4',q),('D4',q),('D4',h), ('E4',q),('G4',q),('G4',h),
     ('E4',q),('D4',q),('C4',q),('D4',q), ('E4',q),('E4',q),('E4',q),('E4',q), ('D4',q),('D4',q),('E4',q),('D4',q), ('C4',w)],
    'right', tempo=100, fingers=RH_FINGER))

AU_CLAIR = [('C4',q),('C4',q),('C4',q),('D4',q), ('E4',h),('D4',h), ('C4',q),('E4',q),('D4',q),('D4',q), ('C4',w)] * 2

# 18. Au clair de la lune (traditional French).
L.append(lesson('18-au-clair-de-la-lune', 18, 'Au Clair de la Lune', 'A gentle French song from the 1700s.',
    AU_CLAIR, 'right', tempo=90, fingers=RH_FINGER))

# 19. Frère Jacques (traditional). The low G of "ding, dang, dong" goes
#     to the left hand.
FJ = [('C4',q),('D4',q),('E4',q),('C4',q)] * 2 + [('E4',q),('F4',q),('G4',h)] * 2 \
   + [('G4',e),('A4',e),('G4',e),('F4',e),('E4',q),('C4',q)] * 2 + [('C4',q),('R',q),('C4',h)] * 2
L.append(multi('19-frere-jacques', 19, 'Frère Jacques', 'A round. Your left hand helps with "ding, dang, dong".', [
    rh(FJ),
    lh([('R',w)] * 6 + [('R',q),('G3',q),('R',h)] * 2, {'G3':1}),
], 'both', tempo=90))

# 20. Middle C position: both thumbs share middle C.
L.append(multi('20-middle-c-position', 20, 'Middle C Position', 'Both thumbs on middle C. The hands take turns.', [
    rh([('C4',q),('D4',q),('E4',q),('F4',q), ('G4',w), ('R',w), ('R',w), ('E4',q),('D4',q),('C4',h), ('R',w), ('R',h),('C4',h)]),
    lh([('R',w), ('R',w), ('C4',q),('B3',q),('A3',q),('G3',q), ('F3',w), ('R',w), ('C4',q),('B3',q),('C4',h), ('G3',h),('R',h)], LH_MID),
], 'both'))

# 21. G position: the right hand moves up to G.
L.append(lesson('21-g-position', 21, 'G Position', 'Move your right thumb up to the G above middle C.',
    [('G4',q),('A4',q),('B4',q),('C5',q), ('D5',w), ('D5',q),('C5',q),('B4',q),('A4',q), ('G4',w),
     ('G4',q),('B4',q),('D5',q),('B4',q), ('G4',w)], 'right', fingers=RH_G))

# 22. F sharp: the key of G has one sharp.
L.append(keyed(lesson('22-meet-f-sharp', 22, 'Meet F Sharp', 'The sharp at the start means every F is F sharp, the black key.',
    [('G4',q),('A4',q),('B4',q),('G4',q), ('F#4',q),('G4',q),('A4',h), ('B4',q),('A4',q),('G4',q),('F#4',q), ('G4',w)],
    'right', fingers=RH_FS), 1))

# 23. B flat: the key of F has one flat.
L.append(keyed(lesson('23-meet-b-flat', 23, 'Meet B Flat', 'The flat at the start means every B is B flat, the black key.',
    [('F4',q),('G4',q),('A4',q),('Bb4',q), ('C5',w), ('C5',q),('Bb4',q),('A4',q),('G4',q), ('F4',w),
     ('A4',q),('Bb4',q),('C5',q),('A4',q), ('F4',w)], 'right', fingers=RH_F), -1))

# 24. Wider intervals in the right hand.
L.append(multi('24-fourths-and-fifths', 24, 'Fourths and Fifths', 'Bigger gaps: thumb with finger 4, then thumb with pinkie.', [
    part('right', [(['C4','E4'],h,[1,3]), (['C4','F4'],h,[1,4]), (['C4','G4'],w,[1,5]),
                   (['D4','G4'],h,[2,5]), (['E4','G4'],h,[3,5]), (['C4','G4'],w,[1,5]),
                   (['C4','F4'],h,[1,4]), (['D4','F4'],h,[2,4]), (['C4','G4'],w,[1,5])]),
], 'right', tempo=72))

# 25. Fifths in the left hand: a solid bass.
L.append(multi('25-left-hand-fifths', 25, 'Left Hand Fifths', 'Pinkie and thumb together make a strong bass.', [
    part('left', [(['C3','G3'],q,[5,1]), (['C3','G3'],q,[5,1]), (['C3','G3'],h,[5,1]),
                  (['D3','G3'],h,[4,1]), (['C3','G3'],h,[5,1]),
                  (['C3','E3'],h,[5,3]), (['C3','G3'],h,[5,1]), (['C3','G3'],w,[5,1])]),
], 'left', tempo=72))

# 26. Three chords in the right hand.
L.append(multi('26-right-hand-chords', 26, 'Right Hand Chords', 'C, F and G chords. Only one or two fingers move each time.', [
    part('right', [(['C4','E4','G4'],w,[1,3,5]), (['C4','F4','A4'],w,[1,4,5]), (['B3','D4','G4'],w,[1,2,5]), (['C4','E4','G4'],w,[1,3,5]),
                   (['C4','E4','G4'],h,[1,3,5]), (['C4','F4','A4'],h,[1,4,5]), (['B3','D4','G4'],h,[1,2,5]), (['C4','E4','G4'],h,[1,3,5])]),
], 'right', tempo=72))

# 27. Au clair de la lune with a left hand. (No C3 under a C4: an octave
#     struck by both hands at once is the ear's weakest case.)
AU_LH = [(['E3','G3'],w,[3,1]), ('C3',w,5), (['E3','G3'],h,[3,1]), (['B2','G3'],h,[5,1]), (['E3','G3'],w,[3,1])] * 2
L.append(multi('27-au-clair-together', 27, 'Au Clair, Hands Together', 'The French song again, with the left hand underneath.', [
    rh(AU_CLAIR), part('left', AU_LH),
], 'both', tempo=80))

# 28. Jingle Bells (James Lord Pierpont, 1857), the chorus.
L.append(multi('28-jingle-bells', 28, 'Jingle Bells', 'The chorus, with a left hand that keeps the beat.', [
    rh([('E4',q),('E4',q),('E4',h), ('E4',q),('E4',q),('E4',h), ('E4',q),('G4',q),('C4',q),('D4',q), ('E4',w),
        ('F4',q),('F4',q),('F4',q),('F4',q), ('F4',q),('E4',q),('E4',q),('E4',e),('E4',e), ('E4',q),('D4',q),('D4',q),('E4',q), ('D4',h),('G4',h)]),
    part('left', [('C3',w,5), ('C3',w,5), ('C3',h,5),('G2',h), ('C3',w,5), (['C3','A3'],w,[5,2]), ('C3',w,5), ('G2',w), ('G2',h),('B2',h)]),
], 'both', tempo=100))

# 29. Minuet in G (attributed to Christian Petzold, c. 1725), first phrase,
#     our simplified arrangement.
MINUET = [('D5',q,5),('G4',e,1),('A4',e,2),('B4',e,3),('C5',e,4), ('D5',q,5),('G4',q,1),('G4',q,1),
          ('E5',q,5),('C5',e,1),('D5',e,2),('E5',e,3),('F#5',e,4), ('G5',q,5),('G4',q,1),('G4',q,1),
          ('C5',q,4),('D5',e,5),('C5',e,4),('B4',e,3),('A4',e,2), ('B4',q,3),('C5',e,4),('B4',e,3),('A4',e,2),('G4',e,1),
          ('F#4',q,1),('G4',e,2),('A4',e,3),('B4',e,4),('G4',e,2), ('A4',dh,3)]
L.append(keyed(multi('29-minuet-in-g', 29, 'Minuet in G', 'A real piece from the 1700s, right hand. Count in three.', [
    part('right', MINUET),
], 'right', tempo=80, ts=(3,4)), 1))

# 30. Minuet in G, hands together.
L.append(keyed(multi('30-minuet-together', 30, 'Minuet in G, Hands Together', 'The minuet with a left hand of long notes. Well done for getting here!', [
    part('right', MINUET),
    part('left', [(['G3','B3'],dh,[5,3]), ('B3',dh,3), ('A3',dh,4), ('B3',dh,3), ('A3',dh,4), ('G3',dh,5), ('D3',dh,5), (['D3','F#3'],dh,[5,3])]),
], 'both', tempo=72, ts=(3,4)), 1))

os.makedirs(OUT, exist_ok=True)
for l in L:
    with open(os.path.join(OUT, l['id'] + '.json'), 'w') as f:
        json.dump(l, f, indent=1)
print(len(L), 'lessons')
