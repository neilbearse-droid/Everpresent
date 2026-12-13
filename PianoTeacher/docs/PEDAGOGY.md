# How Pip teaches

Pip's lessons follow what experienced piano teachers and music-education
research agree on. Each idea maps to code in `PianoEar/Sources/PianoLessons`
(`Teacher.swift`, `Coaching.swift`) and the app's `Teacher/TeacherView.swift`.

| Principle | Where it comes from | What Pip does |
|---|---|---|
| **Sound before symbol** | Suzuki, Kodály, Gordon's Music Learning Theory: children learn music like language, by ear first, then reading. | Copy by ear comes *before* the music is shown. The staff appears only for the next phrase. |
| **Rhythm through the body** | Orff, Dalcroze: feel the pulse before reading it. | Rhythm echo: hear a short rhythm, tap it back on one key. `RhythmJudge` forgives an overall faster or slower tempo and names one fix ("you hurried at the end"). |
| **Spaced review** | Memory research: short, repeated retrieval beats cramming. | Each lesson opens by finding a note from the previous lesson. |
| **Chunk, then chain** | Standard practice advice: learn short phrases, then join them. | Phrases A and B separately, then Put it together. |
| **Practise the hard bit** | Duke, Simmons & Cash (2009): the best pianists stopped and fixed errors at the exact spot. | Any note missed twice triggers a Tricky bit drill on that bar, three times. |
| **Creativity** | Orff, Gordon: improvising builds understanding of tonality. | Duet: Pip asks a musical question, the kid answers with any notes and ends on the home note. No wrong answers. |
| **Process praise, one correction** | Growth-mindset research; good teachers give one specific fix at a time. | Praise names what the kid did ("rock-steady beat", "you stuck with it"), never "you're talented". Corrections name one thing. |
| **Short, frequent, gentle** | Common teacher advice for ages 10 to 12. | 1 to 3 minute lessons, no hearts, retries always allowed, "Show me" when stuck. |

## Sources

- [Sound before symbol: lessons from history (Pianodao)](https://pianodao.com/2015/10/17/sound-before-symbol-lessons-from-history/)
- [Music Learning Theory (Yamaha Music Educators)](https://hub.yamaha.com/music-educators/prof-dev/teaching-tips/music-learning-theory)
- [Practise the hard bit: research briefing (Structural Learning)](https://www.structural-learning.com/research-briefings/practise-the-hard-bit)
- [Piano pedagogy: rhythmic accuracy (Yamaha Music Educators)](https://hub.yamaha.com/music-educators/instruments/piano/piano-pedagogy-rhythmic-accuracy)
- [Types of practice (Yamaha Music Educators)](https://hub.yamaha.com/music-educators/prof-dev/teaching-tips/types-of-practice)
