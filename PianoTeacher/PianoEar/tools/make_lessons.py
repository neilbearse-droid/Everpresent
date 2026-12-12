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
os.makedirs(OUT, exist_ok=True)
for l in L:
    with open(os.path.join(OUT, l['id'] + '.json'), 'w') as f:
        json.dump(l, f, indent=1)
print(len(L), 'lessons')
