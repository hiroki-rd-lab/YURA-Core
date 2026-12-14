import { post } from './bridge';
import { useI18n } from './i18n';

export function StudioGallery({ projects }) {
  const { copy } = useI18n();
  const l = copy.lab;
  const works = projects.flatMap((project) => project.assets.filter((asset) => asset.category === 'works')
    .map((work) => ({ project, work })));
  if (!works.length) return null;
  return <details className="lab-section studio-gallery">
    <summary>{l.galleryTitle(works.length)}</summary>
    <div className="studio-works">
      {works.toSorted((left, right) => right.work.createdAt - left.work.createdAt).map(({ project, work }) => (
        <article className="lab-asset" key={work.id}>
          <h4>{work.title}</h4>
          <p className="lab-muted">{project.title}</p>
          <p className="lab-note">{work.text}</p>
          <div className="lab-actions">
            <button type="button" onClick={() => post('researchPreview', { id: project.id, assetId: work.id })}>{l.openWork}</button>
            <button type="button" onClick={() => post('researchExport', { id: project.id })}>{l.exportWork}</button>
          </div>
        </article>
      ))}
    </div>
  </details>;
}
