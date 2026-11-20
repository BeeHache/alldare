import { test, expect } from '@playwright/test';
import * as fs from 'fs';
import * as path from 'path';
import { fileURLToPath } from 'url';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);

test.describe('Audio Streaming & Playback Engine', () => {
  test('browser audio engine decodes and plays MP3 media without errors', async ({ page }) => {
    // Read the synthetic MP3 fixture and encode as base64 Data URL
    const fixturePath = path.resolve(__dirname, '../fixtures/media/sample.mp3');
    const audioBytes = fs.readFileSync(fixturePath);
    const base64Audio = `data:audio/mp3;base64,${audioBytes.toString('base64')}`;

    // Navigate to page context
    await page.goto('/');

    // Evaluate HTML5 Audio element inside real browser rendering engine
    const playbackResult = await page.evaluate(async (audioSrc) => {
      return new Promise<{
        success: boolean;
        duration: number;
        readyState: number;
        currentTimeAfterPlay: number;
        error: string | null;
      }>((resolve) => {
        const audio = new Audio();
        audio.preload = 'auto';

        audio.onerror = () => {
          resolve({
            success: false,
            duration: 0,
            readyState: audio.readyState,
            currentTimeAfterPlay: 0,
            error: audio.error ? `Code ${audio.error.code}: ${audio.error.message}` : 'Unknown error',
          });
        };

        audio.oncanplay = async () => {
          try {
            await audio.play();
            // Allow 500ms for audio clock to advance
            setTimeout(() => {
              const played = audio.currentTime > 0;
              audio.pause();
              resolve({
                success: played,
                duration: audio.duration,
                readyState: audio.readyState,
                currentTimeAfterPlay: audio.currentTime,
                error: null,
              });
            }, 500);
          } catch (e: any) {
            resolve({
              success: false,
              duration: audio.duration,
              readyState: audio.readyState,
              currentTimeAfterPlay: audio.currentTime,
              error: e.message || String(e),
            });
          }
        };

        audio.src = audioSrc;
      });
    }, base64Audio);

    expect(playbackResult.error).toBeNull();
    expect(playbackResult.readyState).toBeGreaterThanOrEqual(1); // HAVE_METADATA or higher
    expect(playbackResult.duration).toBeGreaterThan(0);
    expect(playbackResult.success).toBe(true);
    expect(playbackResult.currentTimeAfterPlay).toBeGreaterThan(0);
  });
});
