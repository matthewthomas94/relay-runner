# Can Apple Vision supply the lip reader's face anchors? (RR-655)

Date: 2026-12-23. macOS 27.3 on an Apple M4, `VNDetectFaceLandmarksRequest` revision 3, MediaPipe 0.10.33 with the FaceLandmarker file Speechless ships. The crops and the model are described in [`docs/specs/lipread-pipeline.md`](../../docs/specs/lipread-pipeline.md).

## Result

Yes. Vision's anchors sit within 1.3 to 3.5% of the eye distance of MediaPipe's (median, every anchor, every speaker), and the model reads the crops cut from them as well as it reads MediaPipe's. Over 40 phrases and 547 spoken words from six people, the word errors are:

- 162 with MediaPipe's anchors
- 155 with Vision's
- 148 with Vision's after one small correction to the mouth anchor

This does not show that Vision is better. Most of the gap comes from one blurry clip that neither source reads well. It shows that the choice makes no material difference.

## Clips

All are on Wikimedia Commons, single speaker, facing or partly facing the camera. `scripts/lipread/anchors.py` holds their download URLs and SHA-256 digests and fetches them; none is in the repository.

| Clip | Part used | Framing | Source and licence |
|---|---|---|---|
| address | 20 to 70 s | broadcast, head on | [Weekly Address (2009-01-24)](https://commons.wikimedia.org/wiki/File:Weekly_Address_(2009-01-24),_small.ogv), public domain |
| sam | 5 to 50 s | small face, moves and gestures | [Sam speaking English](https://commons.wikimedia.org/wiki/File:WIKITONGUES-_Sam_speaking_English.webm), Bogreudell, CC BY-SA 4.0 |
| sandra | 0 to 44 s | glasses, head tilted, looks away and bows her head | [Sandra speaking English and Guyanese Creole](https://commons.wikimedia.org/wiki/File:WIKITONGUES-_Sandra_speaking_English_and_Guyanese_Creole.webm), Wikitongues and Elise Lieberman, CC BY-SA 4.0 |
| william | 5 to 50 s | small face, dim room | [William speaking English](https://commons.wikimedia.org/wiki/File:WIKITONGUES-_William_speaking_English.webm), Bogreudell, CC BY-SA 4.0 |
| nigel | 8 to 53 s | webcam call, blurry, head turned | [Nigel Short Interview With VOA Persian](https://commons.wikimedia.org/wiki/File:Nigel_Short_Interview_With_VOA_Persian.webm), Voice of America, public domain |
| john | 2 to 47 s | close, beard, head turned and tilted | [John speaking English, Spanish, and Greek](https://commons.wikimedia.org/wiki/File:WIKITONGUES-_John_speaking_English,_Spanish,_and_Greek.webm), Wikitongues and John Kazaklis, CC BY-SA 4.0 |

Each part was converted once to 25 fps, at most 720 pixels high, and both trackers read that same file. They found a face in every frame except in Sandra's clip, where the first frame is black and she later bows her head behind her hands (28 of 1,100 frames missing with Vision, 29 with MediaPipe).

## The mapping

| Anchor | MediaPipe points | Vision region |
|---|---|---|
| Right eye (image left) | 16 around the eye | all 6 points of `leftEye`; Vision names eyes by their side of the image |
| Left eye | 16 around the eye | all 6 points of `rightEye` |
| Nose base | 5 along the nostrils | points 2 to 6 of `nose`, the nostril line |
| Mouth | 40 on the inner and outer lips | all 14 points of `outerLips` and 6 of `innerLips` |

**Correction:** the mouth anchor moves down the face by 0.017 of the distance between the eye anchors (`FaceAnchors.mouthDrop`). "Down" is at a right angle to the eye line, so it follows a tilted head.

## Anchor distance

Distance from MediaPipe's anchor as a percentage of the eye distance: median, with the 95th percentile in brackets. "Before" and "after" are Vision without and with the correction.

| Clip | Eye distance | Anchors | Right eye | Left eye | Nose base | Mouth |
|---|---|---|---|---|---|---|
| address | 69 px | before | 1.5 (3.0) | 1.4 (3.2) | 1.6 (3.5) | 2.5 (4.7) |
|  |  | after | same | same | same | 2.0 (4.1) |
| sam | 74 px | before | 2.5 (4.4) | 1.4 (3.0) | 2.4 (4.4) | 2.0 (4.0) |
|  |  | after | same | same | same | 1.5 (3.3) |
| sandra | 93 px | before | 1.4 (4.2) | 2.6 (5.2) | 2.7 (5.2) | 3.4 (6.0) |
|  |  | after | same | same | same | 2.0 (4.5) |
| william | 70 px | before | 1.3 (2.9) | 1.4 (3.1) | 2.4 (4.1) | 1.7 (3.5) |
|  |  | after | same | same | same | 1.4 (3.3) |
| nigel | 127 px | before | 2.0 (4.3) | 1.3 (3.4) | 2.4 (4.0) | 1.8 (3.6) |
|  |  | after | same | same | same | 1.5 (3.1) |
| john | 113 px | before | 1.7 (3.6) | 2.1 (3.5) | 3.5 (6.0) | 2.5 (4.4) |
|  |  | after | same | same | same | 1.7 (3.4) |

Mean offset from Vision's anchor to MediaPipe's, before the correction, in percent of the eye distance: along the eye line to the image right, then down the face.

| Clip | Right eye | Left eye | Nose base | Mouth |
|---|---|---|---|---|
| address | -0.6, +0.1 | +0.6, +0.5 | -0.1, +0.3 | -1.4, +1.5 |
| sam | -2.1, +0.6 | -0.3, +0.3 | -1.6, +0.8 | -0.2, +1.4 |
| sandra | -0.2, +0.0 | +2.1, +0.8 | +1.8, -1.1 | +0.0, +3.1 |
| william | -0.0, +0.4 | -0.7, +0.3 | -2.0, +0.2 | +0.1, +1.1 |
| nigel | -0.0, +1.1 | -0.2, +0.2 | +1.1, +1.5 | +0.6, +1.3 |
| john | -1.4, +0.2 | +1.8, -0.4 | -0.5, +3.4 | +1.2, +1.9 |

Only the mouth's downward offset is at least 1% in the same direction for everybody (1.1 to 3.1%), so it is the only one corrected. The eye and nose offsets are close to zero or point in different directions from person to person, so a constant would help some and hurt others.

The constant is the mean of the six clips. To check that it is not just fitted to these people, each clip was also corrected with the mean of the other five: the median mouth distance fell in all six, for example from 2.5 to 1.7% for John and from 1.7 to 1.4% for William.

## Decoded text

Each phrase was cut out with 0.2 s before and 0.3 s after, cropped by Speechless's own code from each set of anchors, and decoded by the Python engine (FP32, beam 10). Word errors are insertions, deletions and substitutions against the spoken words.

| Clip | Words spoken | MediaPipe | Vision, before | Vision, after | MediaPipe, nudged |
|---|---|---|---|---|---|
| address | 140 | 11 | 11 | 11 | 13 |
| sam | 114 | 36 | 30 | 31 | 42 |
| sandra | 89 | 31 | 31 | 31 | 31 |
| william | 68 | 10 | 11 | 10 | 9 |
| nigel | 77 | 68 | 66 | 59 | 72 |
| john | 59 | 6 | 6 | 6 | 6 |
| **All** | **547** | **162** | **155** | **148** | **173** |

"Nudged" is a control: MediaPipe's anchors, each moved by 2% of the eye distance in a fixed direction. It shows how much the text changes for a shift that should not matter. Counting words that differ from the plain MediaPipe text:

- Vision, before the correction: 57
- Vision, after: 47
- MediaPipe, nudged: 56

So Vision disagrees with MediaPipe no more than MediaPipe disagrees with itself after a tiny shift. The corrected text is identical in 26 of 40 phrases, against 25 for the nudged control.

## Mouth movement

The phrase detector measures how much the lip opening and mouth width change over 0.19 s, relative to the distance between the outer eye corners. Its thresholds are 0.024 (movement continues) and 0.032 (a phrase starts, two frames in a row).

| Clip | Correlation | Same side of 0.024 | Frames above 0.024, Vision / MediaPipe | Vision's median when MediaPipe's is under 0.012 | Outer-eye distance ratio |
|---|---|---|---|---|---|
| address | 0.87 | 90% | 87% / 83% | 0.014 | 0.993 |
| sam | 0.93 | 90% | 89% / 87% | 0.018 | 0.996 |
| sandra | 0.92 | 92% | 87% / 86% | 0.015 | 0.986 |
| william | 0.85 | 84% | 69% / 68% | 0.013 | 1.015 |
| nigel | 0.87 | 80% | 62% / 49% | 0.013 | 1.001 |
| john | 0.84 | 83% | 58% / 63% | 0.010 | 0.999 |

The thresholds carry over unchanged. Vision looks at every frame afresh while MediaPipe follows the face between frames, so Vision is a little noisier on a still mouth. That would rarely start a phrase by mistake: in 8 of the 626 pairs of frames that MediaPipe calls still.

## Limits

- The spoken words are a machine transcript (Whisper medium.en on the audio), with numbers written out. Where the model writes digits, such as "2013", that counts as errors for every source alike.
- All the footage is of people talking. Nobody sits silently in front of the camera for long, so false starts at rest still need a check with the live camera. If they occur, raise the start threshold slightly.
- Nobody turns to a full profile while speaking, and there is no footage from the app's own 640×480 camera session. Eye distances here are 69 to 127 pixels; much smaller faces are untested.
- Vision's landmarks can change with macOS. `FaceAnchors` returns nothing if the number of points in a region changes, but it would not notice points that keep their number and move.

## Decision

**Vision's anchors are good enough.** The service needs no landmark model: Swift sends each frame with the values of `FaceAnchors`, whose one correction constant is in `Sources/TrueWhisper/FaceAnchors.swift`. The fields are listed in [the pipeline note](../../docs/specs/lipread-pipeline.md#frames-from-the-app).

## Repeating it

After `reference.py model` (see the pipeline note), with ffmpeg and Xcode's `swiftc`, from the repository root:

```bash
uv run --no-project --python 3.12 --with-requirements scripts/lipread/requirements.txt scripts/lipread/anchors.py
```

It takes about 15 minutes on a busy machine. Naming clips limits it to those, and `--keep-tracks` skips the tracking. Results go to `~/Library/Caches/relay-runner/lipread-reference/anchor-clips/<clip>.results.json`.

## All decoded text

"Same" means identical to the MediaPipe column.

### address

| Spoken | MediaPipe | Vision, before | Vision, after |
|---|---|---|---|
| our economy could fall a trillion dollars short of its full capacity which translates into more than twelve thousand dollars in lost income for a family of four | our economy could fall a trillion dollars short of its full capacity which translates into more than 12000 in lost income for a family of four | same | same |
| and we could lose a generation of potential as more young americans are forced to forgo college dreams or the chance to train for the jobs of the future | we could lose a generation of potential as more young americans are forced to forego college dreams or the chance to train for the jobs in the future | same | same |
| in short if we do not act boldly and swiftly | in short if we do not act boldly and swiftly | same | same |
| a bad situation could become dramatically worse that is why i've proposed an american recovery and reinvestment plan to immediately jumpstart job creation | a bad situation could become dramatically worse that is why i've proposed an american recovery and reinvestment plan to immediately jumpstart job creation | same | same |
| as well as long term economic growth i'm pleased to say that both parties in congress are already hard at work on this plan | as well as longterm economic growth i'm pleased to say that both parties in congress should already hard and work on this plan | same | same |
| and i hope to sign it into law in less than a month it's a plan that will save or create three to four million jobs | and i hope to sign it into law in less than a month it's a plan that will save or create three to four million people | and i hope to sign it into law in less than a month it's a plan that will save or create three to four million | same |

### sam

| Spoken | MediaPipe | Vision, before | Vision, after |
|---|---|---|---|
| so much knowledge in one place and it's so easy to access | presents so much knowledge you know in one place and it's so easy to access | so much knowledge you know in one place and it's so easy to access | same |
| i don't need to read the big books go to the libraries | and you need to with the big books or you don't go to the libraries | same | and you need to with the big books or you don't go to the libraries or |
| pay so much to access knowledge | you know paying so much you know to access knowledge | same | same |
| i can just punch in the words and i get what i want | it's just you know punching the words and love i get what i want | i can just you know punch in the words and you know i get what i want | i can just you know punch in the words and you know i get what i want |
| so that is what is amazing about wikipedia | so and that is what is amazing about wikipedia | same | same |
| it's what i love so much i've been able to get a lot of information about wikipedia and it's been amazing | and it's what i love so much i've been able to you know get a lot of information about wikipedia and it's been amazing | same | same |
| i've been able to achieve a lot through the knowledge that i gained through wikipedia | i've been able to achieve a lot through the knowledge that i gained through wikipedia | same | same |
| and it's even more exciting when i learn that you can actually adjust wikipedia | and it's even more exciting when i learned that you know you can actually exist wikipedia | same | same |
| the knowledge that's been added to wikipedia was contributed by people like you | the knowledge that's been had in sweet media it was contributed by people like you people like you | you the knowledge that's been had out into wikipedia it was contributed by people like you | you the knowledge that's been had in wikipedia it was contributed by people like you |

### sandra

| Spoken | MediaPipe | Vision, before | Vision, after |
|---|---|---|---|
| my name is sandra i came from guyana in nineteen ninety five | my name is sandra i came from canada here in 1995 | my name is sandra i came from canada you know in 1995 | my name is tandra i came from canada in 1995 |
| and when i was little i always wanted to come to america | and when i was 10 i always wanted to go up to america | same | same |
| and i came to america | out of my wrist and i came to america | out of my window and i came to america | same |
| and when we was little we always wanted to fly in a plane to come to america or go to a different country | and when we were little we always want to fly in a plane to go to america or go to different country | and when we were selena we always want to fly in a plane to go to america or go to different country | same |
| and it came true it went true | and i had come through in one row | same | same |
| and we were very poor in guyana our father died when i was two years old | and we was very boring ayana our father died well when i was two years old | and we was very boring kyana our father died well when i was two years old | and we was very boring kyana our father died well when i was two years old |
| we were six of us we grew with our grandparents | we were six of us we cooked with our grandparents | we were six of course we cooked with our grandparents | same |
| and that was it | and now what's it | and that was it | same |

### william

| Spoken | MediaPipe | Vision, before | Vision, after |
|---|---|---|---|
| that's been written into law in twenty thirteen | it's been written in june august 2013 | same | same |
| you know that could range from your name to your date of birth | you know that could range from your name to your day of birth | same | same |
| to your address and it categorizes these types of information from the least personal to the most personal | you know your address and it characterizes these types of information from the least personal to the most personal | same | you know your address and it categorizes these types of information from the least personal to the most personal |
| and it uses the concept of consent to make it more rigorous | and it uses the concept of consent to make it more rigorous | same | same |
| in terms of how companies can actually ask for information from their consumers | in terms of how companies can actually ask for information from their consumers | in terms of how companies can actually access for information from their consumers | in terms of how companies can actually access for information from their consumers |
| it places certain information | it places certain information | same | same |

### nigel

| Spoken | MediaPipe | Vision, before | Vision, after |
|---|---|---|---|
| i wouldn't like to predict what the general assembly will do | you know i work as a presenter with january something for you to join | you know i work as a presenter with the january summer of course in june | you know i work as a presenter with the general assembly 42 |
| but if it is passed and the iranian chess federation doesn't alter its position | because i have anticipated assigned to the radio transfederation of tesla user disposition | because i have anticipated designers in the radio transfederation of tesla's orange position | because i have anticipated designers in the radio transfederation of tesla's new disposition |
| then it will be suspended | there i don't believe it was suspended | there i don't believe it was just bound to | same |
| and it will be suspended for as long until we get some guarantees that this thing will not happen again | and it would be as suspended for assault assault thing as i haven't seen is that this thing wood does happen again | and that it would be suspended for assault assault thing as i haven't seen is that this thing won't happen again | and it would be as suspended as for assault assault thing as i haven't seen is that this thing won't happen again |
| you know what we've got is | become wall street regards and | but it works with regards and | but what's with regards is |
| they don't answer questions directly | i still think it's just questions correctly | it's essential to answer questions correct | i don't think it's just questions correctly |
| you know if you ask the federation do you permit the your players or do you | you know if you ask if they're angels you do permit you know uh the you know remains or the | you know if you ask the fear i shouldn't do permit you know uh the you know remains or | you know if you ask the fear i shouldn't do permit the normalities or the |

### john

| Spoken | MediaPipe | Vision, before | Vision, after |
|---|---|---|---|
| my name is john and i wanted to share this video to speak in three different languages to you | is john and i wanted to share this video to speak in three different languages you know | same | is john and i wanted to share this video to speak in three different languages you do |
| all of which are native to myself and my family | all of which are native to myself and my family | same | same |
| i was born in the united states i was born and raised specifically in the dc metro area | i was born in the united states i was born and raised specifically in the dc metro area | same | same |
| but my father is from greece and my mother is from bolivia | but my father's from greece and my mother is from bolivia | same | same |
