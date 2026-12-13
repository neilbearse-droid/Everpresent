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
                  (['C3','E3','G3'],w,[5,3,1]), (['B2','D3','G3'],w,[5,3,1]), (['E3','G3'],w,[3,1]), (['B2','D3','G3'],h,[5,3,1]), (['C3','G3'],h,[5,1])]),
], 'both', tempo=90))

# 13. Twinkle, Twinkle (traditional), hands together.
L.append(multi('13-twinkle-together', 13, 'Twinkle, Twinkle', 'A traditional tune, with a walking left hand.', [
    part('right', [('C4',q,1),('C4',q,1),('G4',q,4),('G4',q,4), ('A4',q,5),('A4',q,5),('G4',h,4),
                   ('F4',q,3),('F4',q,3),('E4',q,2),('E4',q,2), ('D4',q,2),('D4',q,2),('C4',h,1)]),
    part('left', [('C3',w,5), ('F3',h,2),('E3',h,3), ('D3',h,4),('C3',h,5), ('G3',h,1),('C3',h,5)]),
], 'both', tempo=90))

os.makedirs(OUT, exist_ok=True)
for l in L:
    with open(os.path.join(OUT, l['id'] + '.json'), 'w') as f:
        json.dump(l, f, indent=1)
print(len(L), 'lessons')
