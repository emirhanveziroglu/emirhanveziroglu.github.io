-- =====================================================================
-- Bluff Club: starter decks. Safe to re-run: a deck is only filled if it
-- has no questions yet, so your edits are never overwritten.
--
-- Questions with an answer are "truth" questions: players write fakes and
-- try to find the real answer. Questions without an answer are "opinion"
-- questions: everyone votes for their favourite. {player} is replaced by a
-- random player's name.
-- =====================================================================

insert into public.bluff_decks(id, name, description, emoji, builtin) values
  ('b1a0f000-0000-4000-8000-000000000001', 'Word Nerd',
   'Real but rare words. Invent a definition that sounds legit.', '📖', true),
  ('b1a0f000-0000-4000-8000-000000000002', 'Odd Facts',
   'True facts that sound made up. Fill in the blank.', '🧠', true),
  ('b1a0f000-0000-4000-8000-000000000003', 'Wild Kingdom',
   'Strange but true things about animals.', '🦒', true),
  ('b1a0f000-0000-4000-8000-000000000004', 'Friends Edition',
   'Questions about the people playing. No right answer, vote for the best one.', '🎭', true),
  ('b1a0f000-0000-4000-8000-000000000005', 'Hot Takes',
   'Silly prompts with no right answer. Funniest answer wins.', '🔥', true)
on conflict (id) do nothing;

create or replace function pg_temp.seed(p_deck uuid, p_items text[][]) returns void
language plpgsql as $$
declare i int;
begin
  if exists (select 1 from public.bluff_questions where deck_id = p_deck) then return; end if;
  for i in 1 .. array_length(p_items, 1) loop
    insert into public.bluff_questions(deck_id, prompt, answer, created_at)
    values (p_deck, p_items[i][1], nullif(p_items[i][2], ''), clock_timestamp());
  end loop;
end $$;

select pg_temp.seed('b1a0f000-0000-4000-8000-000000000001', array[
  ['What does the word "snollygoster" mean?', 'A shrewd, unprincipled person'],
  ['What does the word "defenestration" mean?', 'Throwing someone out of a window'],
  ['What does the word "borborygmus" mean?', 'A rumbling noise in your stomach'],
  ['What does the word "petrichor" mean?', 'The smell of earth after rain'],
  ['What does the word "callipygian" mean?', 'Having a nicely shaped bottom'],
  ['What is a "gongoozler"?', 'Someone who idly watches boats on a canal'],
  ['What does the word "lethologica" mean?', 'Being unable to remember the word you want'],
  ['What is an "ultracrepidarian"?', 'Someone who gives opinions on things they know nothing about'],
  ['What does the word "pandiculation" mean?', 'Stretching and yawning at the same time'],
  ['What did people in old Edinburgh mean when they shouted "gardyloo"?', 'Watch out, I''m throwing slop out the window'],
  ['What does it mean to "hornswoggle" someone?', 'To cheat or trick them'],
  ['What is a "quockerwodger"?', 'A wooden puppet on strings'],
  ['What does it mean to "absquatulate"?', 'To leave suddenly'],
  ['What does it mean to "bumfuzzle" someone?', 'To confuse them'],
  ['What does "cattywampus" mean?', 'Crooked or askew'],
  ['What does "widdershins" mean?', 'Anticlockwise'],
  ['What does the word "crapulence" mean?', 'Feeling sick from eating or drinking too much'],
  ['What is a "mumpsimus"?', 'Someone who stubbornly sticks to a mistake'],
  ['What does "sialoquent" mean?', 'Spitting while you talk'],
  ['What is an "octothorpe"?', 'The # symbol'],
  ['In a stadium, what is a "vomitory"?', 'An entrance or exit passage for the crowd'],
  ['What does "jentacular" mean?', 'Having to do with breakfast'],
  ['What does the word "apricity" mean?', 'The warmth of the sun in winter'],
  ['What are "phosphenes"?', 'The colours you see when you rub your eyes'],
  ['What is an "agelast"?', 'A person who never laughs'],
  ['What does "nudiustertian" mean?', 'The day before yesterday'],
  ['What is "griffonage"?', 'Handwriting nobody can read'],
  ['What is "formication"?', 'The feeling of insects crawling on your skin'],
  ['What does it mean to "brabble"?', 'To argue loudly about something trivial'],
  ['What is "zoanthropy"?', 'Believing you have turned into an animal'],
  ['What does "lollygag" mean?', 'To dawdle and waste time'],
  ['What is a "tittle"?', 'The dot over a lowercase i or j'],
  ['What is a "snickersnee"?', 'A large knife']
]);

select pg_temp.seed('b1a0f000-0000-4000-8000-000000000002', array[
  ['Honey found in ancient Egyptian tombs was still ___.', 'Edible'],
  ['The shortest war in history, between Britain and Zanzibar in 1896, lasted about ___.', '38 minutes'],
  ['The Eiffel Tower gets about 15 cm taller in summer because ___.', 'The metal expands in the heat'],
  ['Bananas are slightly ___.', 'Radioactive'],
  ['In Switzerland it is illegal to own just one ___, because they get lonely.', 'Guinea pig'],
  ['Scotland''s national animal is the ___.', 'Unicorn'],
  ['On Venus, a single day is longer than a ___.', 'Year'],
  ['Some of the ashes of the man who designed the Pringles can were buried in ___.', 'A Pringles can'],
  ['Cleopatra lived closer in time to the ___ than to the building of the Great Pyramid.', 'Moon landing'],
  ['Nintendo was founded in 1889 as a company that made ___.', 'Playing cards'],
  ['The voice actor of Mickey Mouse was married to the voice actor of ___.', 'Minnie Mouse'],
  ['In colonial America, lobster was so cheap it was fed to ___.', 'Prisoners'],
  ['In the 1830s, ketchup was sold as ___.', 'Medicine'],
  ['Oxford University is older than the ___ Empire.', 'Aztec'],
  ['In medieval times, a "moment" was an actual unit of time equal to ___.', '90 seconds'],
  ['Hot water sometimes freezes faster than cold water. This is called the ___ effect.', 'Mpemba'],
  ['Before it was called Google, the search engine was called ___.', 'BackRub'],
  ['In 1932, the Australian army fought a war against ___ and lost.', 'Emus'],
  ['The largest desert in the world is ___.', 'Antarctica'],
  ['Peanuts are not nuts. They are ___.', 'Legumes'],
  ['A pineapple plant takes about ___ to grow one pineapple.', 'Two years'],
  ['Play-Doh was first sold as ___.', 'Wallpaper cleaner'],
  ['Bubble wrap was originally invented to be used as ___.', 'Wallpaper'],
  ['The first product to have a barcode scanned at a checkout was a pack of ___.', 'Chewing gum'],
  ['The inventor of the frisbee was turned into a frisbee after he died. His name was Walter ___.', 'Morrison'],
  ['The fear of long words is called ___.', 'Hippopotomonstrosesquippedaliophobia'],
  ['The plastic tip at the end of a shoelace is called an ___.', 'Aglet'],
  ['There are more possible games of chess than there are ___ in the observable universe.', 'Atoms'],
  ['A bolt of lightning is about five times hotter than ___.', 'The surface of the sun'],
  ['The Hawaiian alphabet has only ___ letters.', '13']
]);

select pg_temp.seed('b1a0f000-0000-4000-8000-000000000003', array[
  ['Wombat poop is shaped like ___.', 'Cubes'],
  ['A group of flamingos is called a ___.', 'Flamboyance'],
  ['Octopuses have ___ hearts.', 'Three'],
  ['Sea otters ___ while they sleep so they don''t drift apart.', 'Hold hands'],
  ['Butterflies taste things with their ___.', 'Feet'],
  ['A shrimp''s heart is in its ___.', 'Head'],
  ['A group of crows is called a ___.', 'Murder'],
  ['A group of owls is called a ___.', 'Parliament'],
  ['A group of jellyfish is called a ___.', 'Smack'],
  ['Koalas have fingerprints so similar to ___ that they could confuse a crime scene.', 'Humans'],
  ['Giraffes have ___ bones in their neck, the same as humans.', 'Seven'],
  ['Under their white fur, polar bears have ___ skin.', 'Black'],
  ['Cats cannot taste ___.', 'Sweetness'],
  ['A snail''s mouth contains thousands of tiny ___.', 'Teeth'],
  ['Starfish have no ___.', 'Blood'],
  ['In seahorses, it is the males who ___.', 'Give birth'],
  ['Dolphins sleep with one ___ open.', 'Eye'],
  ['Axolotls can regrow their ___.', 'Lost limbs'],
  ['Owls cannot move their ___.', 'Eyes'],
  ['Crows can remember human ___ for years.', 'Faces'],
  ['Honeybees tell each other where flowers are by ___.', 'Dancing'],
  ['A cockroach can live for about a week without its ___.', 'Head'],
  ['Flamingos are pink because of ___.', 'The food they eat'],
  ['Every dog''s ___ print is unique, like a fingerprint.', 'Nose'],
  ['Rats make a laughing sound when they are ___.', 'Tickled'],
  ['The longest recorded flight of a chicken lasted ___.', '13 seconds'],
  ['A blue whale''s heart is roughly the size of a ___.', 'Small car'],
  ['Kangaroos cannot walk ___.', 'Backwards'],
  ['Hippos produce an oily red fluid, nicknamed "___", that works like sunscreen.', 'Blood sweat'],
  ['Some turtles can breathe through their ___.', 'Bottom'],
  ['Male penguins give their partners ___ as a sign of love.', 'Pebbles']
]);

select pg_temp.seed('b1a0f000-0000-4000-8000-000000000004', array[
  ['What is {player}''s secret talent that nobody knows about?', ''],
  ['What would {player} be famous for?', ''],
  ['What is the most {player} thing to say right now?', ''],
  ['What does {player} google at 3 a.m.?', ''],
  ['If {player} came with a warning label, what would it say?', ''],
  ['What is {player}''s autobiography called?', ''],
  ['What would {player} spend a lottery win on first?', ''],
  ['What is {player} secretly afraid of?', ''],
  ['What is the worst job {player} could have?', ''],
  ['What would {player}''s superhero name be?', ''],
  ['What would {player} bring to a desert island?', ''],
  ['What is {player}''s go-to karaoke song?', ''],
  ['What will {player} be doing in 10 years?', ''],
  ['What would {player}''s last words be?', ''],
  ['Which reality show would {player} win?', ''],
  ['What is {player}''s biggest red flag?', ''],
  ['What would {player} name their boat?', ''],
  ['What is {player}''s toxic trait?', ''],
  ['What would {player} get arrested for?', ''],
  ['What is {player}''s spirit animal, and why?', ''],
  ['What is the first thing {player} would do in a zombie apocalypse?', ''],
  ['What is {player}''s villain origin story?', ''],
  ['What would {player}''s dating profile headline be?', ''],
  ['What would a documentary about {player} be called?', ''],
  ['What is {player} weirdly competitive about?', ''],
  ['If {player} opened a restaurant, what would it be called?', ''],
  ['What would {player} do if they were invisible for a day?', ''],
  ['What would {player}''s walk-up song be?', ''],
  ['What is {player} secretly the world''s worst at?', ''],
  ['If {player} started a cult, what would it be about?', ''],
  ['What is {player} thinking about right now?', ''],
  ['What is the most-used word in {player}''s texts?', ''],
  ['What would {player}''s tattoo say?', ''],
  ['What did {player} do last weekend that they''re not telling us?', '']
]);

select pg_temp.seed('b1a0f000-0000-4000-8000-000000000005', array[
  ['The worst thing to hear your pilot say mid-flight', ''],
  ['A terrible name for a perfume', ''],
  ['The worst thing to say on a first date', ''],
  ['A rejected ice cream flavour', ''],
  ['What aliens find most confusing about humans', ''],
  ['The worst possible fortune-cookie message', ''],
  ['A bad slogan for a dentist', ''],
  ['What dogs are really saying when they bark at night', ''],
  ['A terrible theme for a wedding', ''],
  ['The most useless superpower', ''],
  ['What your houseplant thinks of you', ''],
  ['A new Olympic sport that should exist', ''],
  ['The worst thing to find in your pocket', ''],
  ['What the moon does when nobody is looking', ''],
  ['The most useless invention ever', ''],
  ['The worst thing to shout in a library', ''],
  ['A bad name for a hair salon', ''],
  ['What is really in the secret sauce', ''],
  ['The worst gift to give your boss', ''],
  ['A sure sign you''re at a bad party', ''],
  ['The worst advice a grandma could give', ''],
  ['The title of the worst self-help book', ''],
  ['What cats dream about', ''],
  ['A rejected name for a new planet', ''],
  ['The worst thing to say at a job interview', ''],
  ['What your fridge would say if it could talk', '']
]);
