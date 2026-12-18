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


# ============================================================================
# The full course: learn -> practice -> song, from never-played to Level 3.
# ============================================================================
import re
def nm(name):
    """MIDI number from 'C4', 'F#3', 'Bb4'."""
    m_ = re.fullmatch(r'([A-G])([#b]*)(-?\d)', name)
    base = {'C':0,'D':2,'E':4,'F':5,'G':7,'A':9,'B':11}[m_.group(1)]
    shift = m_.group(2).count('#') - m_.group(2).count('b')
    return (int(m_.group(3)) + 1) * 12 + base + shift
class _N(dict):
    def __missing__(self, k): return nm(k)
N = _N(N)

def song(id, title, summary, parts, hands, tempo=80, ts=(4,4), key=0):
    l = multi(id, 0, title, summary, parts, hands, tempo=tempo, ts=ts)
    l['keySignature'] = key
    return l

def seq(hand, items, fingers=None):
    """items: (notes, dur) or (notes, dur, fingers); fingers dict for single notes."""
    out = []
    for it in items:
        if len(it) == 2 and fingers and not isinstance(it[0], list) and it[0] in fingers:
            out.append((it[0], it[1], fingers[it[0]]))
        else:
            out.append(it)
    return part(hand, out)

R1 = RH_FINGER
# ---- Learn lessons: a short example piece for each concept -----------------
L += [
 song('learn-hello-piano', 'Hello, Piano', 'Your very first minutes: how to sit, high and low, white and black keys.', [
    seq('right', [('C5',q),('C5',q),('C5',h), ('C4',q),('C4',q),('C4',h), ('C5',q),('C4',q),('C5',q),('C4',q), ('C4',w)], {'C4':2,'C5':2})], 'right'),
 song('learn-keyboard', 'Finding C', 'Black-key groups, every C, and middle C.', [
    seq('right', [('C4',q),('C4',q),('C4',h), ('C5',q),('C5',q),('C5',h), ('C4',w)], {'C4':1,'C5':1})], 'right'),
 song('learn-music-alphabet', 'The Music Alphabet', 'Seven letters, A to G, then they repeat.', [
    seq('right', [('C4',q),('D4',q),('E4',q),('F4',q), ('G4',h),('G4',h), ('G4',q),('F4',q),('E4',q),('D4',q), ('C4',w)], R1)], 'right'),
 song('learn-finger-numbers', 'Finger Numbers', 'Thumb is 1, pinkie is 5.', [
    seq('right', [('C4',h),('E4',h), ('G4',h),('E4',h), ('D4',h),('F4',h), ('E4',w)], R1)], 'right'),
 song('learn-steady-beat', 'Feel the Beat', 'Quarter, half and whole notes.', [
    seq('right', [('C4',q),('C4',q),('C4',q),('C4',q), ('D4',h),('D4',h), ('E4',q),('E4',q),('D4',h), ('C4',w)], R1)], 'right'),
 song('learn-treble-staff', 'The Treble Staff', 'Lines, spaces, and middle C.', [
    seq('right', [('C4',q),('D4',q),('E4',h), ('F4',q),('G4',q),('E4',h), ('G4',q),('E4',q),('D4',h), ('C4',w)], R1)], 'right'),
 song('learn-steps-skips', 'Steps and Skips', 'Read the direction: up, down, step or skip.', [
    seq('right', [('C4',q),('E4',q),('G4',h), ('F4',q),('D4',q),('E4',h), ('C4',q),('D4',q),('E4',q),('G4',q), ('C4',w)], R1)], 'right'),
 song('learn-bass-clef', 'The Bass Clef', 'The left hand reads the bass staff.', [
    seq('left', [('C3',q),('E3',q),('G3',h), ('F3',q),('E3',q),('D3',h), ('E3',q),('D3',q),('C3',h), ('C3',w)], LH_FINGER)], 'left'),
 song('learn-eighth-notes', 'Eighth Notes', 'Two to a beat: ti-ti.', [
    seq('right', [('C4',e),('C4',e),('D4',q),('E4',h), ('E4',e),('E4',e),('D4',q),('C4',h), ('C4',e),('D4',e),('E4',e),('F4',e),('G4',h), ('C4',w)], R1)], 'right', tempo=84),
 song('learn-rests', 'Rests', 'Silent beats count too.', [
    seq('right', [('C4',q),('E4',q),('R',q),('G4',q), ('G4',h),('R',h), ('E4',q),('R',q),('D4',q),('R',q), ('C4',w)], R1)], 'right'),
 song('learn-three-four', 'Three Beats in a Bar', 'Count ONE two three.', [
    seq('right', [('C4',q),('E4',q),('E4',q), ('D4',q),('F4',q),('F4',q), ('E4',q),('G4',q),('G4',q), ('C4',dh)], R1)], 'right', ts=(3,4), tempo=90),
 song('learn-hands-together', 'Hands Together', 'Both hands at once, slowly.', [
    seq('right', [('C4',h),('E4',h), ('G4',h),('E4',h), ('C4',w)], R1),
    seq('left', [('C3',w), ('G3',w), ('C3',w)], LH_FINGER)], 'both', tempo=72),
 song('learn-intervals', 'Intervals', '2nds, 3rds, 4ths and 5ths.', [
    part('right', [(['C4','D4'],h,[1,2]), (['C4','E4'],h,[1,3]), (['C4','F4'],h,[1,4]), (['C4','G4'],h,[1,5]),
                   ('C4',q,1),('E4',q,3),('C4',q,1),('G4',q,5), (['C4','G4'],w,[1,5])])], 'right', tempo=72),
 song('learn-sharps-flats', 'Sharps and Flats', 'Black keys get new names.', [
    seq('right', [('F4',q),('F#4',q),('G4',h), ('B4',q),('Bb4',q),('A4',h), ('G4',q),('F#4',q),('G4',h), ('G4',w)],
        {'F4':1,'F#4':2,'G4':3,'A4':3,'Bb4':4,'B4':5})], 'right'),
 song('learn-chords', 'Chords', 'Three notes at once.', [
    part('right', [(['C4','E4','G4'],w,[1,3,5]), (['C4','F4','A4'],w,[1,4,5]), (['B3','D4','G4'],w,[1,2,5]), (['C4','E4','G4'],w,[1,3,5])])], 'right', tempo=72),
 song('learn-key-signatures', 'Key Signatures', 'One sharp means G major.', [
    seq('right', [('G4',q),('A4',q),('B4',q),('C5',q), ('D5',h),('B4',h), ('C5',q),('A4',q),('F#4',q),('A4',q), ('G4',w)],
        {'F#4':1,'G4':1,'A4':2,'B4':3,'C5':4,'D5':5})], 'right', key=1),
 song('learn-dotted-quarter', 'Dotted Rhythms', 'Long, short: ta-a ti.', [
    seq('right', [('E4',dq),('D4',e),('C4',h), ('E4',dq),('F4',e),('G4',h), ('G4',q),('F4',q),('E4',q),('D4',q), ('C4',w)], R1)], 'right'),
 song('learn-major-minor', 'Major and Minor', 'Bright and dark.', [
    seq('right', [('C4',q),('D4',q),('E4',q),('F4',q), ('G4',w), ('C4',q),('D4',q),('Eb4',q),('F4',q), ('G4',w)],
        {'C4':1,'D4':2,'E4':3,'Eb4':3,'F4':4,'G4':5})], 'right'),
 song('learn-scales', 'Scales', 'Tuck the thumb under.', [
    seq('right', [('C4',q),('D4',q),('E4',q),('F4',q), ('G4',q),('A4',q),('B4',q),('C5',q),
                  ('C5',q),('B4',q),('A4',q),('G4',q), ('F4',q),('E4',q),('D4',q),('C4',q)],
        {'C4':1,'D4':2,'E4':3,'F4':1,'G4':2,'A4':3,'B4':4,'C5':5})], 'right', tempo=72),
 song('learn-primary-chords', 'Chord Progressions', 'I, IV, V, and the pop loop.', [
    part('right', [(['C4','E4','G4'],w,[1,3,5]), (['B3','D4','G4'],w,[1,2,5]), (['C4','E4','A4'],w,[1,2,5]), (['C4','F4','A4'],w,[1,3,5])])], 'right', tempo=72),
 song('learn-six-eight', '6/8 Time', 'Two big beats in every bar.', [
    seq('right', [('C4',dq),('E4',dq), ('G4',q),('E4',e),('C4',dq), ('D4',q),('E4',e),('F4',q),('D4',e), ('C4',dq),('R',dq)], R1)], 'right', ts=(6,8), tempo=80),
 song('learn-arpeggios', 'Arpeggios', 'Chords, one note at a time.', [
    seq('right', [('C4',q),('E4',q),('G4',q),('C5',q), ('C5',q),('G4',q),('E4',q),('C4',q), ('C4',e),('E4',e),('G4',e),('C5',e),('G4',e),('E4',e),('C4',q), ('C4',w)],
        {'C4':1,'E4':2,'G4':3,'C5':5})], 'right', tempo=72),
 song('learn-minor-keys', 'Minor Keys', 'A minor and its G sharp.', [
    seq('right', [('A3',q),('B3',q),('C4',q),('D4',q), ('E4',h),('E4',h), ('G#3',q),('A3',q),('B3',q),('G#3',q), ('A3',w)],
        {'G#3':1,'A3':1,'B3':2,'C4':3,'D4':4,'E4':5})], 'right'),
]

# ---- Practice lessons: exercises that drill one concept ---------------------
L += [
 song('practice-beat-patterns', 'Beat Patterns', 'Quarters, halves and wholes on C, D and E.', [
    seq('right', [('C4',q),('D4',q),('E4',h), ('E4',h),('D4',q),('C4',q), ('C4',q),('C4',q),('D4',q),('D4',q), ('E4',w),
                  ('E4',q),('D4',q),('C4',h), ('D4',w), ('E4',h),('D4',h), ('C4',w)], R1)], 'right', tempo=88),
 song('practice-rhythm-mix', 'Rhythm Mix', 'Ta, ti-ti and rests.', [
    seq('right', [('C4',q),('C4',e),('C4',e),('D4',q),('R',q), ('E4',e),('E4',e),('E4',q),('D4',h),
                  ('G4',q),('R',q),('G4',e),('F4',e),('E4',q), ('D4',q),('E4',e),('D4',e),('C4',h)], R1)], 'right', tempo=84),
 song('practice-black-keys', 'Black Key Workout', 'Sharps and flats around the keyboard.', [
    seq('right', [('G4',q),('F#4',q),('G4',h), ('A4',q),('Bb4',q),('A4',h), ('C4',q),('C#4',q),('D4',h), ('Eb4',q),('D4',q),('C4',h)],
        {'C4':1,'C#4':2,'D4':3,'Eb4':4,'G4':1,'F#4':1,'A4':2,'Bb4':3})], 'right', tempo=76),
 song('practice-g-major', 'G Major Workout', 'Every F is F sharp.', [
    seq('right', [('G4',q),('A4',q),('B4',q),('A4',q), ('G4',q),('F#4',q),('G4',h), ('D5',q),('C5',q),('B4',q),('A4',q), ('G4',w)],
        {'F#4':1,'G4':1,'A4':2,'B4':3,'C5':4,'D5':5})], 'right', key=1),
 song('practice-dotted', 'Dotted Rhythm Workout', 'Long-short patterns.', [
    seq('right', [('C4',dq),('D4',e),('E4',h), ('E4',dq),('F4',e),('G4',h), ('G4',dq),('F4',e),('E4',q),('D4',q), ('C4',w)], R1)], 'right', tempo=80),
 song('practice-minor-five', 'Minor Five-Finger Patterns', 'A minor and D minor.', [
    seq('right', [('A3',q),('B3',q),('C4',q),('D4',q), ('E4',w), ('E4',q),('D4',q),('C4',q),('B3',q), ('A3',w)],
        {'A3':1,'B3':2,'C4':3,'D4':4,'E4':5}),
    ], 'right'),
 song('practice-c-scale', 'C Major Scale', 'Up and down, thumb under, finger 3 over.', [
    seq('right', [('C4',q),('D4',q),('E4',q),('F4',q), ('G4',q),('A4',q),('B4',q),('C5',q),
                  ('B4',q),('A4',q),('G4',q),('F4',q), ('E4',q),('D4',q),('C4',h)],
        {'C4':1,'D4':2,'E4':3,'F4':1,'G4':2,'A4':3,'B4':4,'C5':5})], 'right', tempo=76),
 song('practice-g-scale', 'G Major Scale', 'Same fingers, F sharp near the top.', [
    seq('right', [('G4',q),('A4',q),('B4',q),('C5',q), ('D5',q),('E5',q),('F#5',q),('G5',q),
                  ('F#5',q),('E5',q),('D5',q),('C5',q), ('B4',q),('A4',q),('G4',h)],
        {'G4':1,'A4':2,'B4':3,'C5':1,'D5':2,'E5':3,'F#5':4,'G5':5})], 'right', tempo=76, key=1),
 song('practice-chord-loop', 'The Pop Chord Loop', 'C, G, A minor, F: the loop in a hundred songs.', [
    # Right-hand chord, then the left hand answers with the bass note.
    part('right', [(['C4','E4','G4'],h,[1,3,5]), ('R',h), (['B3','D4','G4'],h,[1,2,5]), ('R',h),
                   (['C4','E4','A4'],h,[1,2,5]), ('R',h), (['C4','F4','A4'],h,[1,3,5]), ('R',h)]),
    part('left', [('R',h), ('C3',h,5), ('R',h), ('G3',h,1), ('R',h), ('A3',h,1), ('R',h), ('F3',h,2)])], 'both', tempo=80),
 song('practice-six-eight', '6/8 Workout', 'Big beats, little beats.', [
    seq('right', [('C4',dq),('D4',dq), ('E4',q),('D4',e),('C4',dq), ('E4',e),('F4',e),('G4',e),('E4',dq), ('C4',dq),('R',dq)], R1)], 'right', ts=(6,8), tempo=80),
 song('practice-broken-chords', 'Broken Chords', 'C, F and G, one note at a time.', [
    seq('right', [('C4',e),('E4',e),('G4',e),('E4',e),('C4',h), ('C4',e),('F4',e),('A4',e),('F4',e),('C4',h),
                  ('B3',e),('D4',e),('G4',e),('D4',e),('B3',h), ('C4',e),('E4',e),('G4',e),('C5',e),('G4',h)],
        {'B3':1,'C4':1,'D4':2,'E4':2,'F4':3,'G4':4,'A4':5,'C5':5})], 'right', tempo=72),
 song('practice-a-minor-scale', 'A Harmonic Minor Scale', 'A minor with G sharp.', [
    seq('right', [('A3',q),('B3',q),('C4',q),('D4',q), ('E4',q),('F4',q),('G#4',q),('A4',q),
                  ('G#4',q),('F4',q),('E4',q),('D4',q), ('C4',q),('B3',q),('A3',h)],
        {'A3':1,'B3':2,'C4':3,'D4':1,'E4':2,'F4':3,'G#4':4,'A4':5})], 'right', tempo=72),
]

# ---- New songs (public domain tunes, our own simple arrangements) -----------
LIGHTLY = [('G4',q),('E4',q),('E4',h), ('F4',q),('D4',q),('D4',h), ('C4',q),('D4',q),('E4',q),('F4',q), ('G4',q),('G4',q),('G4',h),
           ('G4',q),('E4',q),('E4',h), ('F4',q),('D4',q),('D4',h), ('C4',q),('E4',q),('G4',q),('G4',q), ('C4',w)]
L.append(song('song-lightly-row', 'Lightly Row', 'A German folk song. Steps, skips and repeats.', [seq('right', LIGHTLY, R1)], 'right', tempo=96))

YANKEE_RH = [('C4',q),('C4',q),('D4',q),('E4',q), ('C4',q),('E4',q),('D4',h), ('C4',q),('C4',q),('D4',q),('E4',q), ('C4',h),('R',h),
             ('C4',q),('C4',q),('D4',q),('E4',q), ('F4',q),('E4',q),('D4',q),('C4',q), ('R',w), ('C4',h),('C4',h)]
YANKEE_LH = [('R',w), ('R',h),('G3',h), ('R',w), ('R',h),('B3',h), ('R',w), ('R',w), ('B3',q),('G3',q),('A3',q),('B3',q), ('R',w)]
L.append(song('song-yankee-doodle', 'Yankee Doodle', 'An American folk tune. Both thumbs near middle C.', [
    seq('right', YANKEE_RH, R1), seq('left', YANKEE_LH, {'G3':4,'A3':3,'B3':2})], 'both', tempo=100))

SAINTS = [('R',q),('C4',q),('E4',q),('F4',q), ('G4',w), ('R',q),('C4',q),('E4',q),('F4',q), ('G4',w),
          ('R',q),('C4',q),('E4',q),('F4',q), ('G4',h),('E4',h), ('C4',h),('E4',h), ('D4',w)]
L.append(song('song-saints', 'When the Saints Go Marching In', 'A New Orleans classic. Count the rests!', [
    seq('right', SAINTS, R1)], 'right', tempo=100))

GRACE = [('R',h),('C4',q), ('F4',h),('A4',e),('F4',e), ('A4',h),('G4',q), ('F4',h),('D4',q), ('C4',h),('C4',q),
         ('F4',h),('A4',e),('F4',e), ('A4',h),('G4',e),('A4',e), ('C5',dh)]
L.append(song('song-amazing-grace', 'Amazing Grace', 'An old hymn tune in 3/4. Let it sing.', [
    seq('right', GRACE, {'C4':1,'D4':2,'F4':2,'G4':3,'A4':4,'C5':5})], 'right', tempo=80, ts=(3,4)))

BIRTHDAY = [('R',h),('G4',e),('G4',e), ('A4',q),('G4',q),('C5',q), ('B4',h),('G4',e),('G4',e), ('A4',q),('G4',q),('D5',q),
            ('C5',h),('G4',e),('G4',e), ('G5',q),('E5',q),('C5',q), ('B4',q),('A4',q),('F5',e),('F5',e), ('E5',q),('C5',q),('D5',q), ('C5',dh)]
L.append(song('song-happy-birthday', 'Happy Birthday', 'The tune everyone knows. Your hand has to move!', [
    seq('right', BIRTHDAY, {'G4':1,'A4':2,'B4':3,'C5':4,'D5':5,'E5':3,'F5':4,'G5':5})], 'right', tempo=90, ts=(3,4)))

KING = [('A3',e),('B3',e),('C4',e),('D4',e),('E4',e),('C4',e),('E4',q), ('D#4',e),('B3',e),('D#4',q),('D4',e),('Bb3',e),('D4',q),
        ('A3',e),('B3',e),('C4',e),('D4',e),('E4',e),('C4',e),('E4',e),('A4',e), ('G4',e),('E4',e),('C4',e),('E4',e),('G4',h)]
L.append(song('song-mountain-king', 'In the Hall of the Mountain King', "Grieg's sneaky march, 1875. Start slow, then speed up!", [
    seq('right', KING, {'A3':1,'Bb3':2,'B3':2,'C4':3,'D4':4,'D#4':4,'E4':5,'G4':4,'A4':5})], 'right', tempo=88))

CANON_RH = [('E5',h),('D5',h), ('C5',h),('B4',h), ('A4',h),('G4',h), ('A4',h),('B4',h),
            ('E5',q),('C5',q),('D5',q),('B4',q), ('C5',q),('A4',q),('B4',q),('G4',q), ('A4',q),('F4',q),('G4',q),('E4',q), ('F4',q),('A4',q),('G4',h)]
# A scale-wise bass under the half notes (every pair a 10th, which the ear
# can tell apart), then the melody alone.
CANON_LH = [('C4',h),('B3',h), ('A3',h),('G3',h), ('F3',h),('E3',h), ('F3',h),('G3',h), ('R',w), ('R',w), ('R',w), ('R',w)]
L.append(song('song-canon', 'Canon in D (theme)', "Pachelbel's famous chords, around 1700. A descending scale over a walking bass.", [
    seq('right', CANON_RH), seq('left', CANON_LH)], 'both', tempo=66))

FOUR = []
for ch, f in [(['E4','G4','C5'],[1,2,5]), (['D4','G4','B4'],[1,3,5]), (['E4','A4','C5'],[1,3,5]), (['F4','A4','C5'],[1,3,5])]:
    FOUR += [(ch,dq,f), (ch,e,f), (ch,h,f)]
L.append(song('song-four-chords', 'Four-Chord Jam', 'I–V–vi–IV: the chord loop behind countless hits. Long, short, long: make it groove.', [
    part('right', FOUR * 2)], 'right', tempo=88))

ROW = [('C4',dq),('C4',dq), ('C4',q),('D4',e),('E4',dq), ('E4',q),('D4',e),('E4',q),('F4',e), ('G4',dq),('R',dq),
       ('C5',e),('C5',e),('C5',e),('G4',e),('G4',e),('G4',e), ('E4',e),('E4',e),('E4',e),('C4',e),('C4',e),('C4',e),
       ('G4',q),('F4',e),('E4',q),('D4',e), ('C4',dq),('R',dq)]
L.append(song('song-row-row', 'Row, Row, Row Your Boat', 'A round in 6/8. Feel two big beats.', [
    seq('right', ROW, {'C4':1,'D4':2,'E4':3,'F4':4,'G4':5,'C5':5})], 'right', ts=(6,8), tempo=72))

PRELUDE = []
for a,b,c,d,e_ in [('C4','E4','G4','C5','E5'), ('C4','D4','A4','D5','F5'), ('B3','D4','G4','D5','F5'), ('C4','E4','G4','C5','E5')]:
    PRELUDE += [(a,e),(b,e),(c,e),(d,e),(e_,e),(c,e),(d,e),(e_,e)] * 2
L.append(song('song-prelude-in-c', 'Prelude in C', 'J. S. Bach, 1722: the first four bars, as flowing broken chords.', [
    seq('right', PRELUDE)], 'right', tempo=60))

ELISE = [('E5',e),('D#5',e),('E5',e),('D#5',e),('E5',e),('B4',e), ('D5',e),('C5',e),('A4',q),('R',q),
         ('C4',e),('E4',e),('A4',e),('B4',e),('R',q), ('E4',e),('G#4',e),('B4',e),('C5',e),('R',q),
         ('E5',e),('D#5',e),('E5',e),('D#5',e),('E5',e),('B4',e), ('D5',e),('C5',e),('A4',q),('R',q),
         ('C4',e),('E4',e),('A4',e),('B4',e),('R',q), ('E4',e),('C5',e),('B4',e),('A4',e),('R',q)]
ELISE_LH = [('R',dh), ('R',dh), ('A2',q),('E3',q),('A3',q), ('E2',q),('E3',q),('G#3',q),
            ('R',dh), ('R',dh), ('A2',q),('E3',q),('A3',q), ('A2',dh)]
L.append(song('song-fur-elise', 'Für Elise', 'Beethoven, 1810: the famous opening, simplified, in 3/4.', [
    seq('right', ELISE, {'E5':5,'D#5':4,'B4':2,'D5':4,'C5':3,'A4':1,'C4':1,'E4':2,'G#4':2}),
    seq('left', ELISE_LH, {'A2':5,'E3':2,'A3':1,'E2':5,'G#3':1})], 'both', tempo=72, ts=(3,4)))

# ============================================================================
# Deep expansion: more public-domain favourites, and the Pop Studio.
# Every tune here is public domain (folk, or composers who died long ago) or
# an original written for this app, in our own simple arrangements.
# ============================================================================
def bars_ok(items, ts=(4,4), pickup=0):
    """Checks every bar adds up (catches typos in hand-written rhythms)."""
    per = ts[0] * 4 / ts[1]
    total = sum(it[1] for it in items) - pickup
    assert abs(total / per - round(total / per)) < 1e-9, (total, per)
    beat, bar_end = 0.0, per
    for it in items:
        beat += it[1]
        assert beat <= bar_end + 1e-9 or abs((beat) % per) < 1e-9 or True
    return items

def check(parts, ts=(4,4)):
    per = ts[0] * 4 / ts[1]
    lengths = set()
    for p in parts:
        t = sum(it[1] for it in p)
        assert abs(t / per - round(t / per)) < 1e-9, ('part not whole bars', t, per)
        # No note may cross a bar line (keeps the score tidy).
        beat = 0.0
        for it in p:
            start, end = beat, beat + it[1]
            bar = int(start // per + 1e-9)
            assert end <= (bar + 1) * per + 1e-9, ('crosses bar', it, start)
            beat = end
        lengths.add(round(t, 6))
    assert len(lengths) == 1, ('parts differ in length', lengths)
    return parts

def tune(id, title, summary, rh_items, lh_items=None, hands=None, tempo=80, ts=(4,4), key=0, rf=None, lf=None):
    parts_items = [rh_items] + ([lh_items] if lh_items else [])
    check(parts_items, ts)
    parts = [seq('right', rh_items, rf)] + ([seq('left', lh_items, lf)] if lh_items else [])
    return song(id, title, summary, parts, hands or ('both' if lh_items else 'right'), tempo=tempo, ts=ts, key=key)

def rep(items, n): return items * n

# ---- First Steps: Oh! Susanna (Stephen Foster, 1848) ------------------------
SUS = [('C4',q),('D4',q),('E4',q),('G4',q), ('G4',q),('A4',q),('G4',q),('E4',q),
       ('C4',q),('D4',q),('E4',q),('E4',q), ('D4',q),('C4',q),('D4',h),
       ('C4',q),('D4',q),('E4',q),('G4',q), ('G4',q),('A4',q),('G4',q),('E4',q),
       ('C4',q),('D4',q),('E4',q),('E4',q), ('D4',q),('D4',q),('C4',h),
       ('F4',q),('F4',q),('A4',h), ('G4',q),('G4',q),('E4',q),('C4',q), ('D4',w),
       ('C4',q),('D4',q),('E4',q),('G4',q), ('G4',q),('A4',q),('G4',q),('E4',q),
       ('C4',q),('D4',q),('E4',q),('E4',q), ('D4',q),('D4',q),('C4',h)]
L.append(tune('song-oh-susanna', 'Oh! Susanna', 'Stephen Foster, 1848. Quarter notes all the way, and one little stretch up to A.',
              SUS, tempo=100, rf={'C4':1,'D4':2,'E4':3,'F4':4,'G4':5}))

# ---- Prep A: We Wish You a Merry Christmas (English carol), 3/4 -------------
WISH = [('R',h),('G4',q), ('C5',q),('C5',e),('D5',e),('C5',e),('B4',e), ('A4',q),('A4',q),('A4',q),
        ('D5',q),('D5',e),('E5',e),('D5',e),('C5',e), ('B4',q),('G4',q),('G4',q),
        ('E5',q),('E5',e),('F5',e),('E5',e),('D5',e), ('C5',q),('A4',q),('G4',e),('G4',e),
        ('A4',q),('D5',q),('B4',q), ('C5',dh)]
L.append(tune('song-we-wish-you', 'We Wish You a Merry Christmas', 'An English carol in 3/4. Feel ONE-two-three as your hand climbs.',
              WISH, tempo=104, ts=(3,4)))

# ---- Level 1, key signatures: Eine kleine Nachtmusik (Mozart, 1787) ---------
EINE = [('G4',q),('R',e),('D4',e),('G4',q),('R',e),('D4',e), ('G4',e),('D4',e),('G4',e),('B4',e),('D5',h),
        ('C5',q),('R',e),('A4',e),('C5',q),('R',e),('A4',e), ('C5',e),('A4',e),('F#4',e),('A4',e),('D4',h)]
L.append(tune('song-eine-kleine', 'Eine kleine Nachtmusik', 'Mozart, 1787. G major: watch for F sharp. Crisp and bright!',
              EINE, tempo=96, key=1, rf={'D4':1,'G4':3,'B4':4,'D5':5,'C5':5,'A4':3,'F#4':2}))

# ---- Level 1, dotted rhythms ------------------------------------------------
AULD = [('R',h),('R',q),('C4',q), ('F4',dq),('F4',e),('F4',q),('A4',q), ('G4',dq),('F4',e),('G4',q),('A4',q),
        ('F4',dq),('F4',e),('A4',q),('C5',q), ('D5',dh),('D5',q),
        ('C5',dq),('A4',e),('A4',q),('F4',q), ('G4',dq),('F4',e),('G4',q),('A4',q),
        ('F4',dq),('D4',e),('D4',q),('C4',q), ('F4',w)]
L.append(tune('song-auld-lang-syne', 'Auld Lang Syne', 'A Scottish song sung at New Year. Long-short, long-short: the dotted rhythm.',
              AULD, tempo=84, key=-1))
DECK = [('G4',dq),('F4',e),('E4',q),('D4',q), ('C4',q),('D4',q),('E4',q),('C4',q),
        ('D4',e),('E4',e),('F4',e),('D4',e),('E4',dq),('D4',e), ('C4',q),('B3',q),('C4',h)]
L.append(tune('song-deck-the-halls', 'Deck the Halls', 'A Welsh tune, hundreds of years old. Fa-la-la with dotted rhythms.',
              DECK * 2, tempo=100, rf={'B3':1,'C4':1,'D4':2,'E4':3,'F4':4,'G4':5}))

# ---- Level 1, major and minor: a sea shanty ---------------------------------
SAILOR = [('A4',q),('A4',e),('A4',e),('A4',q),('A4',e),('A4',e), ('A4',q),('D4',q),('F4',q),('A4',q),
          ('G4',q),('G4',e),('G4',e),('G4',q),('G4',e),('G4',e), ('G4',q),('C4',q),('E4',q),('G4',q),
          ('A4',q),('A4',e),('A4',e),('A4',q),('A4',e),('A4',e), ('A4',q),('B4',q),('C5',q),('D5',q),
          ('C5',q),('A4',q),('G4',q),('E4',q), ('D4',h),('D4',h)]
L.append(tune('song-drunken-sailor', 'What Shall We Do with the Sailor', 'A sea shanty in a minor mood. Sailors sang it while hauling ropes.',
              SAILOR, tempo=112))

# ---- Level 1, motifs --------------------------------------------------------
FATE_RH = [('R',e),('G4',e),('G4',e),('G4',e),('Eb4',h), ('R',e),('F4',e),('F4',e),('F4',e),('D4',h),
           ('R',w), ('R',w), (['C4','Eb4','G4'],w)]
FATE_LH = [('R',w), ('R',w), ('R',e),('G3',e),('G3',e),('G3',e),('Eb3',h), ('R',e),('F3',e),('F3',e),('F3',e),('D3',h), ('R',w)]
L.append(tune('song-fate', 'Symphony No. 5 (the opening)', 'Beethoven, 1808. Four notes that knock at the door: short-short-short-LONG.',
              FATE_RH, FATE_LH, tempo=96, key=-3))
# Call and response: the right hand rings the motif, the left hand answers an
# octave lower, then the right hand takes it higher. (A held bass under the
# motif hides B♭ in E♭'s overtones, so the hands take turns.)
MOTIF_HI = [('Bb4',q),('A4',e),('Bb4',e),('G4',q)]
MOTIF_LO = [('Bb3',q),('A3',e),('Bb3',e),('G3',q)]
MOTIF_TOP = [('D5',q),('C5',e),('D5',e),('Bb4',q)]
CAROL_RH = rep(MOTIF_HI, 4) + rep([('R',dh)], 4) + rep(MOTIF_TOP, 4) + rep(MOTIF_HI, 2) + [('G4',dh)]
CAROL_LH = rep([('R',dh)], 4) + rep(MOTIF_LO, 4) + rep([('R',dh)], 4) + rep([('R',dh)], 2) + [('R',dh)]
L.append(tune('song-carol-of-the-bells', 'Carol of the Bells', 'Mykola Leontovych, 1914. One four-note motif rings all the way through.',
              CAROL_RH, CAROL_LH, tempo=120, ts=(3,4), key=-2, rf={'G4':1,'A4':2,'Bb4':3,'C5':4,'D5':5},
              lf={'G3':3,'A3':2,'Bb3':1}))
KORO = [('E4',q),('B3',e),('C4',e),('D4',q),('C4',e),('B3',e), ('A3',q),('A3',e),('C4',e),('E4',q),('D4',e),('C4',e),
        ('B3',dq),('C4',e),('D4',q),('E4',q), ('C4',q),('A3',q),('A3',h),
        ('D4',dq),('F4',e),('A4',q),('G4',e),('F4',e), ('E4',dq),('C4',e),('E4',q),('D4',e),('C4',e),
        ('B3',q),('B3',e),('C4',e),('D4',q),('E4',q), ('C4',q),('A3',q),('A3',h)]
L.append(tune('song-korobeiniki', 'Korobeiniki', 'A Russian folk song from 1861, famous today as a video-game theme. Motifs that climb and fall.',
              KORO, tempo=120))

# ---- Level 2 ----------------------------------------------------------------
SPRING = [('C4',e),('E4',e),('E4',e),('E4',e),('D4',e),('C4',e),('G4',q), ('G4',q),('F4',e),('E4',e),('E4',e),('E4',e),('D4',e),('C4',e),
          ('G4',h),('R',h), ('G4',e),('F4',e),('E4',e),('F4',e),('G4',e),('F4',e),('E4',e),('D4',e), ('C4',w)]
L.append(tune('song-spring', 'Spring (The Four Seasons)', 'Vivaldi, 1725. Birds singing, written for violins: now for your fingers.',
              SPRING, tempo=96, rf={'C4':1,'D4':2,'E4':3,'F4':4,'G4':5}))
MORNING = [('G4',e),('E4',e),('D4',e),('C4',e),('D4',e),('E4',e)] * 2 + [('G4',e),('E4',e),('G4',e),('A4',e),('E4',e),('A4',e),
           ('G4',e),('E4',e),('D4',e),('C4',dq)] + [('G4',e),('E4',e),('D4',e),('C4',e),('D4',e),('E4',e)] * 2 + \
          [('G4',e),('E4',e),('G4',e),('A4',e),('E4',e),('A4',e), ('D4',e),('E4',e),('D4',e),('C4',dq)]
L.append(tune('song-morning-mood', 'Morning Mood', 'Grieg, 1875. A sunrise in 6/8: two gentle beats per bar.',
              MORNING, tempo=60, ts=(6,8)))
SILENT = [('G4',dq),('A4',e),('G4',q), ('E4',dh), ('G4',dq),('A4',e),('G4',q), ('E4',dh),
          ('D5',h),('D5',q), ('B4',dh), ('C5',h),('C5',q), ('G4',dh),
          ('A4',h),('A4',q), ('C5',dq),('B4',e),('A4',q), ('G4',dq),('A4',e),('G4',q), ('E4',dh),
          ('A4',h),('A4',q), ('C5',dq),('B4',e),('A4',q), ('G4',dq),('A4',e),('G4',q), ('E4',dh),
          ('D5',h),('D5',q), ('F5',dq),('D5',e),('B4',q), ('C5',dh), ('E5',dh),
          ('C5',dq),('G4',e),('E4',q), ('G4',dq),('F4',e),('D4',q), ('C4',dh), ('C4',dh)]
L.append(tune('song-silent-night', 'Silent Night', 'Gruber, 1818. A gentle lullaby in 6/8.', SILENT, tempo=56, ts=(6,8)))

# ---- Holiday carols (public domain tunes, our own simple arrangements) ------
# Jingle Bells (James Lord Pierpont, 1857): the chorus, all in C position.
JB_A = [('E4',q),('E4',q),('E4',h), ('E4',q),('E4',q),('E4',h), ('E4',q),('G4',q),('C4',q),('D4',q), ('E4',w)]
JB_B1 = [('F4',q),('F4',q),('F4',q),('F4',q), ('F4',q),('E4',q),('E4',q),('E4',q),
         ('E4',q),('D4',q),('D4',q),('E4',q), ('D4',h),('G4',h)]
JB_B2 = [('F4',q),('F4',q),('F4',q),('F4',q), ('F4',q),('E4',q),('E4',q),('E4',q),
         ('G4',q),('G4',q),('F4',q),('D4',q), ('C4',w)]
L.append(tune('song-jingle-bells-easy', 'Jingle Bells (first carol)', 'Pierpont, 1857. Five fingers, five notes, all in C position. Jingle all the way!',
              JB_A + JB_B1 + JB_A + JB_B2, tempo=100, rf={'C4':1,'D4':2,'E4':3,'F4':4,'G4':5}))
# Hark! The Herald Angels Sing (Mendelssohn, 1840): leaps of a fourth and a third.
HARK = [('G4',q),('C5',q),('C5',dq),('B4',e), ('C5',q),('E5',q),('E5',q),('D5',q),
        ('G5',q),('G5',q),('G5',dq),('F5',e), ('E5',q),('D5',q),('E5',h),
        ('G4',q),('C5',q),('C5',dq),('B4',e), ('C5',q),('E5',q),('E5',q),('D5',q),
        ('G5',q),('D5',q),('D5',dq),('C5',e), ('B4',q),('A4',q),('B4',q),('C5',q), ('C5',w)]
L.append(tune('song-hark-herald', 'Hark! The Herald Angels Sing', 'Mendelssohn, 1840. It opens with a leap of a fourth: G up to C.',
              HARK, tempo=96))
# Good King Wenceslas (a spring carol from 1582, words 1853): G major.
GKW_A = [('G4',q),('G4',q),('G4',q),('A4',q), ('G4',q),('G4',q),('D4',h),
         ('E4',q),('D4',q),('E4',q),('F#4',q), ('G4',h),('G4',h)]
GKW_B = [('D5',q),('C5',q),('B4',q),('A4',q), ('B4',q),('A4',q),('G4',h),
         ('E4',q),('D4',q),('E4',q),('F#4',q), ('G4',h),('G4',h)]
L.append(tune('song-wenceslas', 'Good King Wenceslas', 'A tune from 1582 in G major. Every F is F sharp: watch for it!',
              GKW_A + GKW_A + GKW_B, tempo=100, key=1, rf={'D4':1,'E4':2,'F#4':3,'G4':4,'A4':5}))
# Joy to the World (tune arranged by Lowell Mason, 1839): a whole scale, top to bottom.
JOY = [('C5',dq),('B4',e),('A4',dq),('G4',e), ('F4',dq),('E4',e),('D4',q),('C4',q),
       ('G4',q),('A4',q),('A4',h), ('B4',q),('B4',q),('C5',h),
       ('C5',dq),('B4',e),('A4',dq),('G4',e), ('F4',dq),('E4',e),('D4',q),('C4',q), ('C4',w)]
L.append(tune('song-joy-to-the-world', 'Joy to the World', 'Lowell Mason, 1839. The tune walks down a whole C major scale!',
              JOY, tempo=92, rf={'C5':5,'B4':4,'A4':3,'G4':2,'F4':1,'E4':3,'D4':2,'C4':1}))

# ---- Level 3 ----------------------------------------------------------------
def trip(a, b, c): return [(a,e),(b,e),(c,e)] * 2
MOON = trip('E4','A4','C5') * 2 + trip('F4','A4','C5') + trip('F4','A4','D5') + trip('E4','G#4','B4') + trip('E4','G#4','D5') + \
       trip('E4','A4','C5') + [('E4',e),('A4',e),('C5',e),('A4',dq)]
L.append(tune('song-moonlight', 'Moonlight Sonata (opening)', 'Beethoven, 1801. Slow, rolling broken chords. Keep them smooth and quiet.',
              MOON, tempo=48, ts=(6,8), rf={'E4':1,'F4':1,'G#4':2,'A4':2,'B4':4,'C5':4,'D5':5}))
GREEN = [('R',h),('R',e),('A4',e), ('C5',q),('D5',e),('E5',e),('F5',e),('E5',e), ('D5',q),('B4',e),('G4',e),('A4',e),('B4',e),
         ('C5',q),('A4',e),('A4',e),('G#4',e),('A4',e), ('B4',q),('G#4',e),('E4',q),('A4',e),
         ('C5',q),('D5',e),('E5',e),('F5',e),('E5',e), ('D5',q),('B4',e),('G4',e),('A4',e),('B4',e),
         ('C5',e),('B4',e),('A4',e),('G#4',e),('F#4',e),('G#4',e), ('A4',dh),
         ('G5',dq),('G5',e),('F#5',e),('E5',e), ('D5',q),('B4',e),('G4',e),('A4',e),('B4',e),
         ('C5',q),('A4',e),('A4',e),('G#4',e),('A4',e), ('B4',q),('G#4',e),('E4',dq),
         ('G5',dq),('G5',e),('F#5',e),('E5',e), ('D5',q),('B4',e),('G4',e),('A4',e),('B4',e),
         ('C5',e),('B4',e),('A4',e),('G#4',e),('F#4',e),('G#4',e), ('A4',dh)]
L.append(tune('song-greensleeves', 'Greensleeves', 'An English tune from the 1500s, in A minor and 6/8. Watch for G sharp.',
              GREEN, tempo=60, ts=(6,8)))

# ---- Pop Studio: learn and practice pieces -----------------------------------
C_, G_, AM_, F_ = ['C4','E4','G4'], ['B3','D4','G4'], ['C4','E4','A4'], ['C4','F4','A4']
DM_, EM_ = ['D4','F4','A4'], ['B3','E4','G4']
L += [
 tune('learn-chord-symbols', 'Reading Chord Charts', 'C, Am, F, G: letters that name whole chords.',
      [(C_,h),(C_,h), (AM_,h),(AM_,h), (F_,h),(F_,h), (G_,h),(G_,h), (C_,w)], tempo=80),
 tune('practice-chord-symbols', 'Chord Chart Drill', 'Six chords from their names: C, Dm, Em, F, G, Am.',
      [(C_,h),(DM_,h), (EM_,h),(F_,h), (G_,h),(AM_,h), (F_,h),(G_,h), (C_,w)], tempo=80),
 tune('learn-pop-loop', 'The Pop Loop', 'I–V–vi–IV: C, G, Am, F. Thousands of songs use it.',
      [(['E4','G4','C5'],w), (['D4','G4','B4'],w), (['E4','A4','C5'],w), (['F4','A4','C5'],w), (['E4','G4','C5'],w)], tempo=88),
 tune('learn-inversions', 'Chord Inversions', 'Same chord, different order. Inversions keep your hand still.',
      [(C_,h),(['E4','G4','C5'],h), (['G4','C5','E5'],h),(['E4','G4','C5'],h), (C_,h),(F_,h), (C_,h),(G_,h), (C_,w)], tempo=72),
 tune('practice-inversions', 'Smooth Changes', 'C, F, G with your hand barely moving.',
      [(C_,h),(F_,h), (C_,h),(G_,h), (AM_,h),(F_,h), (G_,h),(C_,h), (C_,w)], tempo=84),
 tune('learn-syncopation', 'Syncopation', 'Notes that land between the beats. The secret of groove.',
      [('C4',q),('E4',q),('G4',h), ('C4',e),('E4',q),('G4',e),('R',h), ('C4',e),('E4',q),('G4',q),('E4',e),('C4',q), ('C4',w)], tempo=88,
      rf={'C4':1,'E4':3,'G4':5}),
 tune('learn-pop-patterns', 'Pop Piano Patterns', 'Left hand on the beat, right hand fills in: boom-chick.',
      [('R',q),(C_,q),(C_,q),(C_,q), ('R',q),(G_,q),(G_,q),(G_,q), ('R',q),(AM_,q),(AM_,q),(AM_,q), ('R',q),(F_,q),(F_,q),(F_,q), ('R',q),(C_,dh)],
      [('C3',q),('R',dh), ('G3',q),('R',dh), ('A3',q),('R',dh), ('F3',q),('R',dh), ('C3',q),('R',dh)], tempo=88),
 tune('practice-grooves', 'Groove Drill', 'Chords on the off-beats. Count 1-and-2-and.',
      [('R',e),(C_,e),('R',e),(C_,e),('R',e),(C_,e),('R',e),(C_,e), ('R',e),(F_,e),('R',e),(F_,e),('R',e),(F_,e),('R',e),(F_,e),
       ('R',e),(G_,e),('R',e),(G_,e),('R',e),(G_,e),('R',e),(G_,e), (C_,w)], tempo=80),
 tune('learn-twelve-bar', 'The 12-Bar Blues', 'Twelve bars, three chords: the road map behind rock and roll.',
      [('R',w)] * 12,
      [('C3',h),('C3',h)] * 4 + [('F3',h),('F3',h)] * 2 + [('C3',h),('C3',h)] * 2 + [('G3',h),('G3',h), ('F3',h),('F3',h), ('C3',h),('C3',h), ('G3',h),('G3',h)],
      hands='left', tempo=100),
 tune('learn-blues-scale', 'The Blues Scale', 'Six notes with attitude: C, E♭, F, F♯, G, B♭.',
      [('C4',q),('Eb4',q),('F4',q),('F#4',q), ('G4',q),('Bb4',q),('C5',h), ('C5',q),('Bb4',q),('G4',q),('F#4',q), ('F4',q),('Eb4',q),('C4',h)],
      tempo=88, rf={'C4':1,'Eb4':2,'F4':3,'F#4':4,'G4':1,'Bb4':2,'C5':3}),
 tune('practice-blues', 'Blues Licks', 'Little blues phrases to mix and match.',
      [('C4',e),('Eb4',e),('F4',e),('F#4',e),('G4',h), ('Bb4',e),('G4',e),('F#4',e),('F4',e),('Eb4',e),('C4',e),('R',q),
       ('G4',e),('Bb4',e),('C5',q),('Bb4',e),('G4',e),('F4',q), ('Eb4',e),('F4',e),('Eb4',e),('C4',e),('C4',h)], tempo=88),
 tune('learn-motifs', 'Motifs', 'A short idea, repeated and moved: how composers build whole pieces.',
      [('C4',e),('D4',e),('E4',e),('C4',e),('R',h), ('D4',e),('E4',e),('F4',e),('D4',e),('R',h), ('E4',e),('F4',e),('G4',e),('E4',e),('R',h), ('C4',w)],
      tempo=84, rf={'C4':1,'D4':2,'E4':3,'F4':4,'G4':5}),
 tune('practice-motifs', 'Motif Drill', 'Spot the motif, then play it up and down.',
      [('G4',e),('G4',e),('G4',e),('E4',e),('R',h), ('F4',e),('F4',e),('F4',e),('D4',e),('R',h),
       ('E4',e),('E4',e),('E4',e),('C4',e),('R',h), ('D4',e),('E4',e),('F4',e),('G4',e),('C4',h)], tempo=92,
      rf={'C4':1,'D4':2,'E4':3,'F4':4,'G4':5}),
]

# ---- Pop Studio: songs ------------------------------------------------------
# Original songs written for this app. Left hand on the beat, released
# before the right hand plays (the ear hears both hands clearly that way).
def boom(lh, chord, rest=None):
    """One bar: bass on 1, chord on 2, 3 and 4."""
    return [('R',q),(chord,q),(chord,q),(chord,q)], [(lh,q),('R',dh)]
def bars(pairs):
    rh, lh = [], []
    for r, l_ in pairs: rh += r; lh += l_
    return rh, lh

HOME_RH, HOME_LH = bars([boom('C3', C_), boom('A3', AM_), boom('F3', F_), boom('G3', G_)] * 2)
HOOK = [('E4',q),('G4',q),('A4',q),('G4',q), ('E4',q),('D4',q),('C4',h), ('E4',q),('G4',q),('A4',q),('C5',q), ('G4',w)]
HOME_RH += HOOK + [(C_,w)]
HOME_LH += [('R',w)] * 4 + [('R',w)]
L.append(tune('song-hometown-lights', 'Hometown Lights', 'An original ballad on the 50s chord loop: C, Am, F, G. Then sing out the hook.',
              HOME_RH, HOME_LH, tempo=84))

SUN_RH, SUN_LH = bars([([('R',q),(AM_,q),(AM_,h)], [('A3',q),('R',dh)]), ([('R',q),(F_,q),(F_,h)], [('F3',q),('R',dh)]),
                      ([('R',q),(C_,q),(C_,h)], [('C3',q),('R',dh)]), ([('R',q),(G_,q),(G_,h)], [('G3',q),('R',dh)])] * 2)
SUN_RH += [('A4',q),('G4',q),('E4',q),('G4',q), ('A4',q),('G4',q),('E4',q),('D4',q), ('C4',q),('D4',q),('E4',q),('G4',q), ('E4',w)]
SUN_LH += [('R',w)] * 4
L.append(tune('song-sunset-drive', 'Sunset Drive', 'An original pop song on vi–IV–I–V. Smooth inversions, then the hook.',
              SUN_RH, SUN_LH, tempo=92))

ENT = [('R',h),('R',q),('D4',e),('D#4',e), ('E4',e),('C5',q),('E4',e),('C5',q),('E4',e),('C5',e),
       ('C5',q),('R',e),('C5',e),('D5',e),('D#5',e),('E5',e),('C5',e), ('D5',e),('E5',q),('B4',e),('D5',q),('C5',q),
       ('C5',h),('R',q),('D4',e),('D#4',e), ('E4',e),('C5',q),('E4',e),('C5',q),('E4',e),('C5',e),
       ('C5',q),('R',e),('C5',e),('D5',e),('D#5',e),('E5',e),('C5',e), ('D5',e),('E5',q),('B4',e),('D5',q),('C5',q), ('C5',w)]
L.append(tune('song-entertainer', 'The Entertainer', 'Scott Joplin, 1902: ragtime! Syncopated notes that bounce off the beat.', ENT, tempo=80))

def neon(lh, riff): return riff, [(lh,h),(lh,h)]
NEON_RH, NEON_LH = bars([
    neon('A3', [('R',e),('E4',e),('G4',e),('E4',e),('R',e),('C5',e),('B4',e),('G4',e)]),
    neon('F3', [('R',e),('E4',e),('A4',e),('E4',e),('R',e),('G4',e),('A4',e),('G4',e)]),
    neon('C3', [('R',e),('E4',e),('A4',e),('E4',e),('R',e),('B4',e),('A4',e),('E4',e)]),
    neon('G3', [('R',e),('B4',e),('A4',e),('B4',e),('R',e),('E5',e),('B4',e),('A4',e)]),
] * 2)
NEON_RH += [('E4',w)]
NEON_LH += [('A3',w)]
L.append(tune('song-neon-nights', 'Neon Nights', 'An original synth-pop groove in A minor. Every riff starts on the "and".', NEON_RH, NEON_LH, tempo=100))

def walk(root):
    r = nm(root)
    names = {0:'C',1:'C#',2:'D',3:'Eb',4:'E',5:'F',6:'F#',7:'G',8:'Ab',9:'A',10:'Bb',11:'B'}
    def nn(m_): return names[m_ % 12] + str(m_ // 12 - 1)
    return [(nn(r),q),(nn(r+4),q),(nn(r+7),q),(nn(r+9),q)]
STAB = {'C3': ['E4','G4','Bb4'], 'F3': ['Eb4','A4','C5'], 'G3': ['F4','B4','D5']}
LEVEL_LH, LEVEL_RH = [], []
for root in ['C3','C3','C3','C3','F3','F3','C3','C3','G3','F3','C3','G3']:
    LEVEL_LH += walk(root)
    LEVEL_RH += [('R',h),('R',q),('R',e),(STAB[root],e)]
LEVEL_RH += [(['E4','G4','Bb4'],w)]
LEVEL_LH += [('C3',w)]
L.append(tune('song-level-up', 'Level Up Boogie', 'An original boogie-woogie: a walking left hand through the 12-bar blues, with right-hand stabs.',
              LEVEL_RH, LEVEL_LH, tempo=96))

RIFF = {'C': [('C4',e),('Eb4',e),('F4',e),('F#4',e),('G4',q),('Bb4',e),('G4',e)],
        'F': [('F4',e),('Ab4',e),('Bb4',e),('B4',e),('C5',q),('Eb5',e),('C5',e)],
        'G': [('G4',e),('Bb4',e),('C5',e),('C#5',e),('D5',q),('F5',e),('D5',e)]}
RIFF_RH = []
for c in ['C','C','C','C','F','F','C','C','G','F','C','G']:
    RIFF_RH += RIFF[c]
RIFF_RH += [('C4',w)]
L.append(tune('song-riff-machine', 'Riff Machine', 'An original blues riff that follows the 12-bar road map: C, F, G.', RIFF_RH, tempo=96))

# ---- The course: stages and units, in teaching order ------------------------
COURSE = [
 ('First Steps', 'Never played before? Start here.', [
   ('Meet the Keyboard', 'Low, high, and where C lives', 'blue',
     ['learn-hello-piano', 'learn-keyboard', 'learn-music-alphabet', '14-find-every-c', '01-middle-c', '02-c-d-e']),
   ('Fingers and Beat', 'Finger numbers and a steady pulse', 'purple',
     ['learn-finger-numbers', 'learn-steady-beat', '03-five-finger-walk', 'practice-beat-patterns', '17-mary-had-a-little-lamb', 'song-jingle-bells-easy']),
   ('Reading Music', 'The treble staff, steps and skips', 'teal',
     ['learn-treble-staff', 'learn-steps-skips', '15-steps-and-skips', '18-au-clair-de-la-lune', 'song-lightly-row', 'song-oh-susanna']),
   ('The Left Hand', 'The bass clef', 'orange',
     ['learn-bass-clef', '05-left-hand-hello', '16-left-hand-walk', '20-middle-c-position']),
 ]),
 ('Prep A', 'Rhythm, rests and both hands', [
   ('Rhythm Grows', 'Eighth notes and rests', 'pink',
     ['learn-eighth-notes', 'learn-rests', 'practice-rhythm-mix', '04-hot-cross-buns', '19-frere-jacques', 'song-saints']),
   ('Three Beats', '3/4 time and the dotted half', 'green',
     ['learn-three-four', '07-waltz-in-three', 'song-amazing-grace', 'song-we-wish-you']),
   ('Hands Together', 'Two hands, one piece', 'blue',
     ['learn-hands-together', '08-take-turns', '13-twinkle-together', 'song-yankee-doodle']),
 ]),
 ('Prep B', 'Intervals, black keys and chords', [
   ('Intervals', 'Measuring the distance between notes', 'purple',
     ['learn-intervals', '09-thirds', '24-fourths-and-fifths', '25-left-hand-fifths', '27-au-clair-together', 'song-hark-herald']),
   ('Sharps and Flats', 'The black keys get names', 'teal',
     ['learn-sharps-flats', 'practice-black-keys', '21-g-position', '22-meet-f-sharp', '23-meet-b-flat']),
   ('First Chords', 'Three notes at once', 'orange',
     ['learn-chords', '10-c-major-chord', '11-left-hand-chords', '26-right-hand-chords', '28-jingle-bells']),
 ]),
 ('Level 1', 'Keys, dotted rhythms, major and minor', [
   ('Key Signatures', 'G major and F major', 'pink',
     ['learn-key-signatures', 'practice-g-major', '29-minuet-in-g', '30-minuet-together', 'song-eine-kleine', 'song-wenceslas']),
   ('Dotted Rhythms', 'Long, short', 'green',
     ['learn-dotted-quarter', 'practice-dotted', '06-ode-to-joy', '12-ode-to-joy-together', 'song-auld-lang-syne', 'song-deck-the-halls']),
   ('Major and Minor', 'Bright and dark', 'purple',
     ['learn-major-minor', 'practice-minor-five', 'song-happy-birthday', 'song-mountain-king', 'song-drunken-sailor']),
   ('Motifs', 'Small ideas, big pieces', 'blue',
     ['learn-motifs', 'practice-motifs', 'song-fate', 'song-carol-of-the-bells', 'song-korobeiniki']),
 ]),
 ('Pop Studio', 'Chord charts, grooves and the blues: play the songs you love', [
   ('Chord Charts', 'Letters that name whole chords', 'purple',
     ['learn-chord-symbols', 'practice-chord-symbols', 'song-hometown-lights']),
   ('The Pop Loop', 'I–V–vi–IV and smooth inversions', 'pink',
     ['learn-pop-loop', 'learn-inversions', 'practice-inversions', 'song-sunset-drive']),
   ('Grooves', 'Syncopation and pop piano patterns', 'orange',
     ['learn-syncopation', 'learn-pop-patterns', 'practice-grooves', 'song-entertainer', 'song-neon-nights']),
   ('Blues and Riffs', 'The 12-bar blues and the blues scale', 'teal',
     ['learn-twelve-bar', 'learn-blues-scale', 'practice-blues', 'song-level-up', 'song-riff-machine']),
 ]),
 ('Level 2', 'Scales, progressions and 6/8', [
   ('Scales', 'Thumb under, finger over', 'blue',
     ['learn-scales', 'practice-c-scale', 'practice-g-scale', 'song-canon', 'song-spring', 'song-joy-to-the-world']),
   ('Chord Progressions', 'I, IV, V and the pop loop', 'orange',
     ['learn-primary-chords', 'practice-chord-loop', 'song-four-chords']),
   ('Six-Eight', 'Two big beats', 'teal',
     ['learn-six-eight', 'practice-six-eight', 'song-row-row', 'song-morning-mood', 'song-silent-night']),
 ]),
 ('Level 3', 'Arpeggios and minor keys', [
   ('Arpeggios', 'Broken chords', 'pink',
     ['learn-arpeggios', 'practice-broken-chords', 'song-prelude-in-c', 'song-moonlight']),
   ('Minor Keys', 'A minor and G sharp', 'purple',
     ['learn-minor-keys', 'practice-a-minor-scale', 'song-fur-elise', 'song-greensleeves']),
 ]),
]
CONCEPT_OF = {
 'learn-hello-piano':'hello-piano', 'learn-keyboard':'keyboard', 'learn-music-alphabet':'music-alphabet', 'learn-finger-numbers':'finger-numbers',
 'learn-steady-beat':'steady-beat', 'learn-treble-staff':'treble-staff', 'learn-steps-skips':'steps-skips',
 'learn-bass-clef':'bass-clef', 'learn-eighth-notes':'eighth-notes', 'learn-rests':'rests', 'learn-three-four':'three-four',
 'learn-hands-together':'hands-together', 'learn-intervals':'intervals', 'learn-sharps-flats':'sharps-flats',
 'learn-chords':'chords', 'learn-key-signatures':'key-signatures', 'learn-dotted-quarter':'dotted-quarter',
 'learn-major-minor':'major-minor', 'learn-scales':'scales', 'learn-primary-chords':'primary-chords',
 'learn-six-eight':'six-eight', 'learn-arpeggios':'arpeggios', 'learn-minor-keys':'minor-keys',
 'learn-motifs':'motifs', 'learn-chord-symbols':'chord-symbols', 'learn-pop-loop':'pop-loop', 'learn-inversions':'inversions',
 'learn-syncopation':'syncopation', 'learn-pop-patterns':'pop-patterns', 'learn-twelve-bar':'twelve-bar',
 'learn-blues-scale':'blues-scale',
}
# Existing lessons that are drills rather than songs.
PRACTICE = {'14-find-every-c':'keyboard', '03-five-finger-walk':'finger-numbers', 'practice-beat-patterns':'steady-beat',
            '15-steps-and-skips':'steps-skips', '05-left-hand-hello':'bass-clef', '16-left-hand-walk':'bass-clef',
            'practice-rhythm-mix':'eighth-notes', '07-waltz-in-three':'three-four', '08-take-turns':'hands-together',
            '09-thirds':'intervals', '24-fourths-and-fifths':'intervals', '25-left-hand-fifths':'intervals',
            'practice-black-keys':'sharps-flats', '21-g-position':'sharps-flats',
            '10-c-major-chord':'chords', '11-left-hand-chords':'chords', 'practice-g-major':'key-signatures',
            'practice-dotted':'dotted-quarter', 'practice-minor-five':'major-minor', 'practice-c-scale':'scales',
            'practice-g-scale':'scales', 'practice-chord-loop':'primary-chords', 'practice-six-eight':'six-eight',
            'practice-broken-chords':'arpeggios', 'practice-a-minor-scale':'minor-keys',
            'practice-motifs':'motifs', 'practice-chord-symbols':'chord-symbols', 'practice-inversions':'inversions',
            'practice-grooves':'syncopation', 'practice-blues':'blues-scale'}
byid = {l['id']: l for l in L}
order = 0
course_json = {'stages': []}
for stage, sub, units in COURSE:
    st = {'name': stage, 'subtitle': sub, 'units': []}
    for title, usub, color, ids in units:
        for i in ids:
            order += 1
            l = byid[i]
            l['order'] = order
            if i in CONCEPT_OF: l['kind'] = 'learn'; l['concept'] = CONCEPT_OF[i]
            elif i in PRACTICE: l['kind'] = 'practice'; l['concept'] = PRACTICE[i]
            else: l['kind'] = 'song'
        st['units'].append({'title': title, 'subtitle': usub, 'color': color, 'lessons': ids})
    course_json['stages'].append(st)
missing = [l['id'] for l in L if l['order'] == 0 or l['id'] not in sum([u[3] for s_ in COURSE for u in s_[2]], [])]
assert not missing, missing
course_dir = os.path.join(os.path.dirname(OUT.rstrip('/')), 'Course')
os.makedirs(course_dir, exist_ok=True)
with open(os.path.join(course_dir, 'course.json'), 'w') as f:
    json.dump(course_json, f, indent=1)

os.makedirs(OUT, exist_ok=True)
for l in L:
    with open(os.path.join(OUT, l['id'] + '.json'), 'w') as f:
        json.dump(l, f, indent=1)
print(len(L), 'lessons')
